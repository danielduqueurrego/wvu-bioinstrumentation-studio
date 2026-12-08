import { describe, expect, it } from 'vitest';
import { copyShortcut, detectPlatform, fileManagerName, osErrorLabel, pathSeparator, portNameWording } from './platform';

const WEBVIEW2 = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0';
const WKWEBVIEW = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)';

describe('platform detection', () => {
  it('recognizes the Windows and macOS web views', () => {
    expect(detectPlatform(WEBVIEW2)).toBe('windows');
    expect(detectPlatform(WKWEBVIEW)).toBe('macos');
  });

  it('treats Node and the test DOMs as Windows, whatever computer runs the tests', () => {
    expect(detectPlatform('Node.js/22')).toBe('windows');
    expect(detectPlatform('Mozilla/5.0 (X11; Darwin arm64) AppleWebKit/537.36 (KHTML, like Gecko) HappyDOM/20.14.6')).toBe('windows');
    expect(detectPlatform('')).toBe('windows');
    expect(detectPlatform(undefined)).toBe('windows');
    expect(detectPlatform()).toBe('windows');
  });
});

describe('platform wording', () => {
  it('keeps the Windows texts and uses the macOS names on a Mac', () => {
    expect([pathSeparator('windows'), fileManagerName('windows'), copyShortcut('windows'), portNameWording('windows'), osErrorLabel('windows')])
      .toEqual(['\\', 'File Explorer', 'Ctrl+C', 'COM number', 'Windows error']);
    expect([pathSeparator('macos'), fileManagerName('macos'), copyShortcut('macos'), portNameWording('macos'), osErrorLabel('macos')])
      .toEqual(['/', 'Finder', '⌘C', 'port name', 'macOS error']);
  });
});
