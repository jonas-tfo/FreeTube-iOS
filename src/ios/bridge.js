/**
 * iOS replacement for the Electron preload script (src/preload/interface.js).
 *
 * It has to be the first module in the bundle, because it
 * - provides `window.ftElectron`, backed by the Swift code in ios/FreeTube
 * - routes cross-origin requests through the native networking stack, as WKWebView enforces CORS
 *   and doesn't let us set the `Origin`, `Referer`, `Sec-Fetch-*` and `Cookie` headers that YouTube expects.
 *   See ios/FreeTube/AppSchemeHandler.swift for the other side of that.
 * - fills in the file picker APIs that WebKit lacks
 */

/**
 * @param {string} command
 * @param {Record<string, any>} [args]
 * @returns {Promise<any>}
 */
export function callNative(command, args = {}) {
  return window.webkit.messageHandlers.freetube.postMessage({ command, ...args })
}

function send(command, args) {
  callNative(command, args).catch((error) => console.error(`Native command "${command}" failed`, error))
}

// #region base64

/** @param {ArrayBuffer | Uint8Array} data */
function toBase64(data) {
  const bytes = data instanceof Uint8Array ? data : new Uint8Array(data)
  let binary = ''
  // String.fromCharCode has an argument limit, so go through the data in chunks
  for (let i = 0; i < bytes.length; i += 0x8000) {
    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000))
  }
  return btoa(binary)
}

/** @param {string} base64 */
function fromBase64(base64) {
  return Uint8Array.from(atob(base64), (char) => char.charCodeAt(0)).buffer
}

// #endregion base64

// #region networking

/** @type {{ authorization: string, url: string } | null} */
let invidiousAuthorization = null

const originalFetch = window.fetch.bind(window)

/**
 * @param {RequestInfo | URL} input
 * @param {RequestInit} [init]
 */
window.fetch = async function (input, init = {}) {
  const request = input instanceof Request ? input : null
  const url = new URL(request ? request.url : input, window.location.href)

  if (url.protocol !== 'https:' && url.protocol !== 'http:') {
    return originalFetch(input, init)
  }

  const method = (init.method ?? request?.method ?? 'GET').toUpperCase()
  const headers = new Headers(init.headers ?? request?.headers)

  if (invidiousAuthorization && url.href.startsWith(invidiousAuthorization.url)) {
    headers.set('Authorization', invidiousAuthorization.authorization)
  }

  let body = init.body
  if (body == null && request && method !== 'GET' && method !== 'HEAD') {
    body = await request.arrayBuffer()
  }

  const response = await originalFetch(`${window.location.origin}/__proxy__?url=${encodeURIComponent(url.href)}`, {
    method,
    headers,
    body,
    signal: init.signal ?? request?.signal,
    cache: 'no-store'
  })

  // Callers expect the real URL here, not the one of the proxy
  Object.defineProperty(response, 'url', { value: response.headers.get('X-Final-Url') ?? url.href })

  return response
}

// #endregion networking

// #region file pickers

class PickerAbortError extends Error {
  name = 'AbortError'
}

window.showOpenFilePicker = () => {
  return new Promise((resolve, reject) => {
    const input = document.createElement('input')
    // No `accept` as iOS greys out files with extensions that it doesn't know, like FreeTube's .db exports
    input.type = 'file'
    input.style.display = 'none'

    input.addEventListener('change', () => {
      const file = input.files[0]
      input.remove()
      resolve([{ kind: 'file', name: file.name, getFile: async () => file }])
    })
    input.addEventListener('cancel', () => {
      input.remove()
      reject(new PickerAbortError('The user cancelled the file picker'))
    })

    document.body.append(input)
    input.click()
  })
}

window.showSaveFilePicker = async ({ suggestedName }) => {
  /** @type {BlobPart[]} */
  const parts = []

  return {
    kind: 'file',
    name: suggestedName,
    createWritable: async () => ({
      write: async (content) => { parts.push(content) },
      // The location is picked here, as iOS needs the finished file for the export sheet
      close: async () => {
        await exportFile(suggestedName, await new Blob(parts).arrayBuffer())
      }
    })
  }
}

/**
 * @param {string} filename
 * @param {ArrayBuffer} contents
 * @returns {Promise<boolean>}
 */
function exportFile(filename, contents) {
  return callNative('exportFile', { filename, data: toBase64(contents) })
}

// #endregion file pickers

// #region ftElectron

/** @type {((route: any) => void) | undefined} */
let changeViewHandler
/** @type {((url: string) => void) | undefined} */
let openUrlHandler

// Called from Swift
window.ftNativeOpenUrl = (url) => {
  openUrlHandler?.(url)
}

const noop = () => {}

window.ftElectron = {
  // The user agent that the native networking code uses, it's a desktop one,
  // so that YouTube doesn't redirect us to the mobile website
  userAgent: window.ftNativeUserAgent,

  getSystemLocale: async () => navigator.language,
  isWaylandPlatform: async () => false,

  // There is only one window
  openInNewWindow: (path, query) => {
    changeViewHandler?.({ path, query: query ?? undefined })
  },

  enableProxy: noop,
  disableProxy: noop,

  setInvidiousAuthorization: (authorization, url) => {
    invidiousAuthorization = authorization ? { authorization, url } : null
  },
  clearInvidiousAuthorization: () => {
    invidiousAuthorization = null
  },

  startPowerSaveBlocker: () => send('keepAwake', { enabled: true }),
  stopPowerSaveBlocker: () => send('keepAwake', { enabled: false }),

  getReplaceHttpCache: async () => false,
  getDisableHardwareAcceleration: async () => false,
  toggleReplaceHttpCache: noop,
  toggleDisableHardwareAcceleration: noop,

  requestPiP: noop,
  requestFullscreen: noop,

  playerCacheGet: async (key) => {
    const data = await callNative('cacheRead', { key })
    return data === null ? undefined : fromBase64(data)
  },
  playerCacheSet: async (key, value) => {
    await callNative('cacheWrite', { key, data: toBase64(value) })
  },

  generatePoToken: (videoId, context, initialAttestationData, ytConfig) => {
    return callNative('generatePoToken', { videoId, context, initialAttestationData, ytConfig })
  },

  chooseDefaultFolder: noop,
  writeToDefaultFolder: exportFile,
  relaunch: () => window.location.reload(),

  openInExternalPlayer: noop,
  handleOpenInExternalPlayerResult: noop,

  setZoomFactor: (factor) => {
    if (typeof factor === 'number' && factor > 0) {
      // Without a width, WebKit makes the layout as wide as fits on the screen at this scale, also after rotating.
      // WKWebView's pageZoom would shrink the page without using the space that frees up.
      document.querySelector('meta[name="viewport"]').content =
        `initial-scale=${factor}, minimum-scale=${factor}, maximum-scale=${factor}, viewport-fit=cover`
    }
  },

  getNavigationHistory: async () => [],

  handleChangeView: (handler) => {
    changeViewHandler = handler
  },
  handleOpenUrl: (handler) => {
    openUrlHandler = handler
    // Returns the URL that the app was launched with, if there was one
    callNative('ready').then((url) => {
      if (url) {
        handler(url)
      }
    }).catch(console.error)
  },
  handleUpdateSearchInputText: noop,

  // There are no other windows to sync with
  handleSyncSettings: noop,
  handleSyncHistory: noop,
  handleSyncSearchHistory: noop,
  handleSyncProfiles: noop,
  handleSyncPlaylists: noop,
  handleSyncSubscriptionCache: noop
}

// #endregion ftElectron

// #region background playback

// WebKit pauses videos when the app goes into the background, but it lets us resume them straight afterwards.
// Only do that for a short period, so that the pause button on the lock screen still works.
const BACKGROUND_RESUME_WINDOW_MS = 2000

let wasPlaying = false
let backgroundedAt = 0

const getVideo = () => /** @type {HTMLVideoElement | null} */ (document.querySelector('video.player'))

function resumeAfterBackgrounding() {
  if (wasPlaying && Date.now() - backgroundedAt < BACKGROUND_RESUME_WINDOW_MS) {
    const video = getVideo()
    if (video?.paused && !video.ended) {
      video.play().catch(console.error)
    }
  }
}

// Called from Swift, before WebKit pauses the video
window.ftNativeWillResignActive = () => {
  const video = getVideo()
  wasPlaying = !!video && !video.paused
}

window.ftNativeDidEnterBackground = () => {
  backgroundedAt = Date.now()
  resumeAfterBackgrounding()
  setTimeout(resumeAfterBackgrounding, 250)
  setTimeout(resumeAfterBackgrounding, 1000)
}

document.addEventListener('pause', (event) => {
  if (event.target === getVideo() && backgroundedAt > 0) {
    setTimeout(resumeAfterBackgrounding, 50)
  }
}, true)

window.ftNativeWillEnterForeground = () => {
  backgroundedAt = 0
}

// #endregion background playback

// #region theme

// The web view stops at the safe area, so tell the native side how to colour the area around it
let lastColours = ''

function syncColours() {
  const style = getComputedStyle(document.body)
  const isTopNavColoured = document.body.classList.contains('topNavBarColor') ||
    document.querySelector('.topNavBarColor') !== null

  const top = style.getPropertyValue(isTopNavColoured ? '--primary-color' : '--card-bg-color').trim()
  const bottom = style.getPropertyValue(window.innerWidth <= 680 ? '--side-nav-color' : '--bg-color').trim()

  const colours = `${top}|${bottom}`
  if (top && bottom && colours !== lastColours) {
    lastColours = colours
    send('setColours', { top: normaliseColour(top), bottom: normaliseColour(bottom) })
  }
}

const colourContext = document.createElement('canvas').getContext('2d', { willReadFrequently: true })

/** @param {string} colour any valid CSS colour */
function normaliseColour(colour) {
  colourContext.fillStyle = colour
  colourContext.fillRect(0, 0, 1, 1)
  return Array.from(colourContext.getImageData(0, 0, 1, 1).data.slice(0, 3))
}

document.addEventListener('DOMContentLoaded', () => {
  new MutationObserver(() => requestAnimationFrame(syncColours))
    .observe(document.body, { attributes: true, subtree: false })
  window.addEventListener('resize', syncColours)
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', syncColours)
  setTimeout(syncColours, 500)
})

// #endregion theme
