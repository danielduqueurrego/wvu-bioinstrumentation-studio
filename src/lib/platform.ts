/**
 * The system the app runs on, from the backend's `get_platform_info`, read
 * once at startup. The page never guesses it from the browser.
 *
 * The Windows version includes the Arduino tools that Restore WVU Firmware
 * and Repair Arduino tools need; the Mac version does not, and its students
 * restore boards on a Windows computer. Until the answer arrives (and in
 * tests that do not set it) the page behaves as on Windows.
 */
import { getContext, setContext } from 'svelte';
import { readable, type Readable } from 'svelte/store';

export type PlatformOs = 'windows' | 'macos' | 'linux';

/** Rust `PlatformInfo` (snake_case). */
export type PlatformInfo = {
  os: PlatformOs;
  /** Restore WVU Firmware and Repair Arduino tools are available. */
  firmware_tools_available: boolean;
};

export const WINDOWS_PLATFORM: PlatformInfo = { os: 'windows', firmware_tools_available: true };

export type PlatformText = {
  /** The app that Show in folder opens. */
  fileManager: string;
  /** The copy shortcut named when the clipboard is unavailable. */
  copyShortcut: string;
  /** The folder separator in a path shown to the student. */
  pathSeparator: string;
};

export function platformText(os: PlatformOs): PlatformText {
  if (os === 'macos') return { fileManager: 'Finder', copyShortcut: '⌘C', pathSeparator: '/' };
  if (os === 'linux') return { fileManager: 'The file manager', copyShortcut: 'Ctrl+C', pathSeparator: '/' };
  return { fileManager: 'File Explorer', copyShortcut: 'Ctrl+C', pathSeparator: '\\' };
}

const PLATFORM_CONTEXT = Symbol('platform');

/** The page shares the platform with every component below it. */
export function setPlatformContext(platform: Readable<PlatformInfo>): void {
  setContext(PLATFORM_CONTEXT, platform);
}

/** The platform the page shared, or Windows for a component shown on its own. Call during component setup. */
export function platformContext(): Readable<PlatformInfo> {
  return getContext<Readable<PlatformInfo> | undefined>(PLATFORM_CONTEXT) ?? readable(WINDOWS_PLATFORM);
}
