# Resources

Files `scripts/bundle.sh` copies into Flurry.app.

- `Flurry.icns`: the app icon. Drawn by `LogoRaster` (Sources/FlurryCore). To remake it:
  `swift build && .build/debug/flurry-dev iconset /tmp/Flurry.iconset && iconutil -c icns /tmp/Flurry.iconset -o Resources/Flurry.icns`
- `Fonts/BricolageGrotesque-ExtraBold.ttf`: the display typeface for headlines and big numbers,
  under the SIL Open Font License (`Fonts/OFL.txt`). The app registers it for its own process at
  launch; without the file it falls back to the system's heavy face.
