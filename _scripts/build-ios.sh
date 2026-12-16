#!/bin/bash
# Builds an unsigned build/ios/FreeTube.ipa for SideStore, AltStore and similar tools, which sign it during installation.
# Pass --with-my-data to include the data of the FreeTube app on this Mac (subscriptions, history, playlists, settings),
# that creates build/ios/FreeTube-with-my-data.ipa, which you shouldn't share.
# Pass --web-only to just update ios/web, e.g. before running the app from Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PWD/node_modules/.bin:$PATH"

export NODE_ENV=production
webpack --mode=production --config _scripts/webpack.ios.config.js
webpack --config _scripts/webpack.botGuardScript.config.js
node _scripts/prepareIosWeb.mjs "$@"

[[ " $* " == *" --web-only "* ]] && exit

name=FreeTube
[[ " $* " == *" --with-my-data "* ]] && name=FreeTube-with-my-data

version=$(node -p "require('./package.json').version")

xcodebuild -quiet -project ios/FreeTube.xcodeproj -target FreeTube -configuration Release -sdk iphoneos \
  SYMROOT="$PWD/build/ios/products" OBJROOT="$PWD/build/ios/intermediates" \
  MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=""

cd build/ios
rm -rf Payload "$name.ipa"
mkdir Payload
cp -R products/Release-iphoneos/FreeTube.app Payload/
zip -qry "$name.ipa" Payload
rm -rf Payload
echo "Built $PWD/$name.ipa"
