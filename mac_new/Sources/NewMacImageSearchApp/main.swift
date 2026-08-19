// main.swift - 应用入口
import AppKit

// 确保应用作为常规 GUI 应用显示在 Dock 中
NSApplication.shared.setActivationPolicy(.regular)

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate

// 使用 NSApp.run() 替代 NSApplicationMain()
// NSApplicationMain 依赖 Info.plist / nib，在 SPM 项目直接运行可执行文件时不可靠
NSApplication.shared.run()
