/**
 * Drop-in replacement for the parts of localforage that NeDB uses.
 *
 * Stores the databases as files in the app's Application Support folder instead of in IndexedDB,
 * so that WebKit can't evict them and they are included in device backups.
 */
const { callNative } = require('./bridge')
const { importBundledData } = require('./importBundledData')

/** @type {Map<string, string | null>} */
const cache = new Map()

/** @type {Promise<void> | undefined} */
let importPromise

const store = {
  async getItem(key) {
    // Has to finish before NeDB reads any of the databases
    importPromise ??= importBundledData(callNative)
      .catch((error) => console.error('Importing the bundled data failed', error))
    await importPromise

    if (!cache.has(key)) {
      cache.set(key, await callNative('storageRead', { key }))
    }
    return cache.get(key)
  },

  async setItem(key, value) {
    const previous = cache.get(key)
    cache.set(key, value)

    // NeDB's data files are append-only logs, so most of the time we only have to send the new lines
    if (previous && value.length > previous.length && value.startsWith(previous)) {
      await callNative('storageAppend', { key, value: value.slice(previous.length) })
    } else {
      await callNative('storageWrite', { key, value })
    }
  },

  async removeItem(key) {
    cache.set(key, null)
    await callNative('storageDelete', { key })
  }
}

module.exports = { createInstance: () => store }
