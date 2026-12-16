/**
 * Merges the data that `_scripts/build-ios.sh --with-my-data` put into the app with the data on the device.
 * Nothing on the device gets removed and every bundled data set is only imported once.
 */

const MARKER_KEY = 'imported-data'

/**
 * Reads NeDB's append-only log format
 * @param {string} contents
 */
function parseDatabase(contents) {
  const records = new Map()
  const other = []

  for (const line of contents.split('\n')) {
    if (line === '') { continue }

    let record
    try {
      record = JSON.parse(line)
    } catch {
      continue // NeDB ignores corrupt lines too
    }

    if (record.$$deleted) {
      records.delete(record._id)
    } else if (record._id === undefined) {
      other.push(record)
    } else {
      records.set(record._id, record)
    }
  }

  return { records, other }
}

/**
 * @param {object[]} existing
 * @param {object[]} imported
 * @param {string} key
 */
function union(existing = [], imported = [], key) {
  const keys = new Set(existing.map((item) => item[key]))
  return [...existing, ...imported.filter((item) => !keys.has(item[key]))]
}

/** Combines two versions of the same record, the one on the device wins if they can't be merged */
const MERGERS = {
  profiles: (device, imported) => ({
    ...device,
    subscriptions: union(device.subscriptions, imported.subscriptions, 'id')
  }),
  playlists: (device, imported) => ({
    ...device,
    videos: union(device.videos, imported.videos, 'playlistItemId')
  }),
  history: (device, imported) => imported.timeWatched > device.timeWatched ? imported : device
}

/** @param {(command: string, args: object) => Promise<any>} callNative */
export async function importBundledData(callNative) {
  const response = await fetch('/import.json')
  if (!response.ok) { return }

  const { id, databases } = await response.json()
  if (await callNative('storageRead', { key: MARKER_KEY }) === id) { return }

  for (const [name, importedRecords] of Object.entries(databases)) {
    const key = `${name}.db`
    const { records, other } = parseDatabase(await callNative('storageRead', { key }) ?? '')

    for (const imported of importedRecords) {
      const device = records.get(imported._id)
      records.set(imported._id, device ? (MERGERS[name]?.(device, imported) ?? device) : imported)
    }

    const lines = [...records.values(), ...other].map((record) => JSON.stringify(record) + '\n')
    await callNative('storageWrite', { key, value: lines.join('') })
  }

  await callNative('storageWrite', { key: MARKER_KEY, value: id })
}
