// Puts the web parts of the iOS app into ios/web, which Xcode copies into the app
import { createHash } from 'crypto'
import { cp, readFile, rm, writeFile } from 'fs/promises'
import { homedir } from 'os'
import { join } from 'path'

const root = join(import.meta.dirname, '..')
const output = join(root, 'ios/web')

await rm(output, { recursive: true, force: true })
await cp(join(root, 'dist/ios'), output, { recursive: true })

// PoTokenGenerator.swift passes this to callAsyncJavaScript, so it has to be a function body instead of a module
const script = await readFile(join(root, 'dist/botGuardScript.js'), 'utf-8')
const [exportStatement, functionName] = script.match(/export\s*{\s*(\w+) as default\s*};?/)

await writeFile(join(output, 'botGuard.js'), `
const fetch = async (url, { method = 'GET', headers = {}, body } = {}) => {
  const response = await window.webkit.messageHandlers.botGuardFetch.postMessage({ url: String(url), method, headers, body })
  return {
    url,
    status: response.status,
    ok: response.status >= 200 && response.status < 300,
    text: async () => response.body,
    json: async () => JSON.parse(response.body)
  }
};
${script.replace(exportStatement, '')};
return await ${functionName}(videoId, JSON.parse(context), JSON.parse(initialAttestationData), JSON.parse(ytConfig));
`)

// Puts this Mac's FreeTube data into the app, src/ios/importBundledData.js merges it into the phone's data
if (process.argv.includes('--with-my-data')) {
  const source = join(homedir(), 'Library/Application Support/FreeTube')
  // These only make sense on the computer they were set on
  const skippedSettings = ['uiScale', 'bounds']

  const databases = {}
  for (const name of ['settings', 'profiles', 'playlists', 'history', 'search-history', 'subscription-cache']) {
    const records = new Map()
    for (const line of (await readFile(join(source, `${name}.db`), 'utf-8')).split('\n')) {
      if (line === '') { continue }

      const record = JSON.parse(line)
      if (record.$$deleted) {
        records.delete(record._id)
      } else if (record._id !== undefined && !(name === 'settings' && skippedSettings.includes(record._id))) {
        records.set(record._id, record)
      }
    }
    databases[name] = [...records.values()]
  }

  const json = JSON.stringify(databases)
  const id = createHash('sha256').update(json).digest('hex')
  await writeFile(join(output, 'import.json'), `{"id":"${id}","databases":${json}}`)
}
