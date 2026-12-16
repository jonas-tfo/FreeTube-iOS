// Builds the renderer for the iOS app in ios/, based on the Electron renderer config
const path = require('path')
const { DefinePlugin, ProvidePlugin } = require('webpack')
const HtmlWebpackPlugin = require('html-webpack-plugin')
const config = require('./webpack.renderer.config')
const ProcessLocalesPlugin = require('./ProcessLocalesPlugin')
const { sigFrameSrc, sigFrameCspHash } = require('./sigFrameConfig').sigFrameTemplateParameters

const root = path.join(__dirname, '..')

config.name = 'ios'
config.entry = {
  renderer: [path.join(root, 'src/ios/bridge.js'), path.join(root, 'src/renderer/main.js')]
}
config.output.path = path.join(root, 'dist/ios')
config.output.copy = [
  ...(config.output.copy ?? []),
  {
    from: 'static',
    to: 'static',
    globOptions: {
      ignore: ['**/.*', '**/static/locales/**', '**/static/pwabuilder-sw.js', '**/static/manifest.json']
    }
  }
]

Object.assign(config.resolve.alias, {
  DB_HANDLERS_ELECTRON_RENDERER_OR_WEB$: path.join(root, 'src/datastores/handlers/web.js'),
  localforage$: path.join(root, 'src/ios/nativeStorage.js')
})
// WebKit might not have the Sanitizer API, so we need the real DOMPurify as the fallback
delete config.resolve.alias.dompurify$

// WebKit doesn't support the `csp` attribute on iframes, so put the policy inside the document instead
const policy = `default-src 'none'; script-src '${sigFrameCspHash}' 'unsafe-eval'`
const sigFrameTemplateParameters = {
  sigFrameCspHash,
  sigFrameSrc: sigFrameSrc.replace(
    encodeURIComponent('<!doctype html>'),
    encodeURIComponent(`<!doctype html><meta http-equiv="Content-Security-Policy" content="${policy}">`)
  )
}

config.plugins = config.plugins.map((plugin) => {
  if (plugin instanceof DefinePlugin) {
    return new DefinePlugin({ ...plugin.definitions, 'process.platform': "'darwin'", 'process.env.IS_IOS': true })
  } else if (plugin instanceof HtmlWebpackPlugin) {
    return new HtmlWebpackPlugin({ ...plugin.userOptions, templateParameters: sigFrameTemplateParameters })
  } else if (plugin instanceof ProcessLocalesPlugin) {
    plugin.compress = false
  }
  return plugin
})

// NeDB runs in the renderer instead of in Electron's main process and its dependencies expect this to exist
config.plugins.push(new ProvidePlugin({ process: 'process/browser.js' }))

module.exports = config
