/**
 * The few student-facing differences between Windows and macOS: path
 * separators, the file manager's name, the copy shortcut and port wording.
 *
 * The platform is read from the web view's user agent, which is synchronous
 * and needs no backend command: WebView2 reports "Windows NT", WKWebView
 * "Macintosh; Intel Mac OS X" on both Apple Silicon and Intel Macs. Anything
 * else, including Node and the test DOMs, counts as Windows, so tests keep
 * their Windows fixtures and pass a platform explicitly for macOS cases.
 */
export type Platform = 'windows' | 'macos';

export function detectPlatform(userAgent: string | undefined = globalThis.navigator?.userAgent): Platform {
  return /Macintosh|Mac OS X/.test(userAgent ?? '') ? 'macos' : 'windows';
}

/** The platform this page runs on. */
export const PLATFORM: Platform = detectPlatform();

/** The separator shown between folder names. */
export function pathSeparator(platform: Platform = PLATFORM): string {
  return platform === 'macos' ? '/' : '\\';
}

/** The program that Show in folder opens. */
export function fileManagerName(platform: Platform = PLATFORM): string {
  return platform === 'macos' ? 'Finder' : 'File Explorer';
}

/** The keyboard shortcut for copying selected text. */
export function copyShortcut(platform: Platform = PLATFORM): string {
  return platform === 'macos' ? '⌘C' : 'Ctrl+C';
}

/** What identifies a board's port to a student ("COM number" on Windows). */
export function portNameWording(platform: Platform = PLATFORM): string {
  return platform === 'macos' ? 'port name' : 'COM number';
}

/** The label of a raw operating-system error code in Advanced details. */
export function osErrorLabel(platform: Platform = PLATFORM): string {
  return platform === 'macos' ? 'macOS error' : 'Windows error';
}
