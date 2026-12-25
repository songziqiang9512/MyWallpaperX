//
//  DedicatedWebWallpaperHostCompatibilityScript+Bootstrap.swift
//  MyWallpaperX
//

let webCompatibilityScriptBootstrap = #"""
(() => {
  // This host only renders desktop wallpaper, never a system screen saver.
  if (!('wallpaperGetUtilities' in window)) {
    window.wallpaperGetUtilities = () => ({
      isScreensaver: () => false,
      isWallpaper: () => true
    });
  }
"""#
+ webCompatibilityScriptScheduling
+ "\n"
+ webCompatibilityScriptBootstrapFoundation
+ "\n"
+ webCompatibilityScriptBootstrapPlugins
+ "\n"
+ webCompatibilityScriptBootstrapResourceRewriting
