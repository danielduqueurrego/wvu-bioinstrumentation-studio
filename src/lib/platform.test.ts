import { describe, expect, it } from 'vitest';
import { platformText, WINDOWS_PLATFORM } from './platform';
import {
  ARDUINO_TOOLS_FAILURE_MESSAGES,
  CONNECTION_FAILURE_MESSAGES,
  FAULT_ORIGIN_MESSAGES,
  FIRMWARE_FAILURE_MESSAGES,
  problemBanner,
  restoreElsewhere,
  withoutFirmwareTools,
  type PlainMessage,
  type ProblemInput
} from './messages';
import { boardStatus, type BoardStatusInput } from './board-panel';
import { readinessChecklist, type ChecklistInput } from './readiness';
import { effectiveRecordingFolder } from './project-folder';

/** Every "restore the firmware" instruction says where (a Windows computer). */
function restoreIsPlaced(text: string): boolean {
  return [...text.matchAll(/\brestore the (?:WVU )?firmware(?: again)?/gi)]
    .every((match) => text.slice(match.index + match[0].length).startsWith(' on a Windows computer'));
}

describe('the system the app runs on', () => {
  it('behaves as on Windows until the backend answers', () => {
    expect(WINDOWS_PLATFORM).toEqual({ os: 'windows', firmware_tools_available: true });
  });

  it('names each system’s file manager, copy shortcut, and folder separator', () => {
    expect(platformText('windows')).toEqual({ fileManager: 'File Explorer', copyShortcut: 'Ctrl+C', pathSeparator: '\\' });
    expect(platformText('macos')).toEqual({ fileManager: 'Finder', copyShortcut: '⌘C', pathSeparator: '/' });
    expect(platformText('linux').pathSeparator).toBe('/');
  });
});

describe('the Mac version, which includes no Arduino tools', () => {
  it('says where to restore in every restore instruction, once', () => {
    expect(restoreElsewhere('Restore the WVU firmware to update it.'))
      .toBe('Restore the WVU firmware on a Windows computer to update it.');
    expect(restoreElsewhere('If it still fails, restore the WVU firmware.'))
      .toBe('If it still fails, restore the WVU firmware on a Windows computer.');
    expect(restoreElsewhere('Restore the WVU firmware again when you are ready.'))
      .toBe('Restore the WVU firmware again on a Windows computer when you are ready.');
    expect(restoreElsewhere('Verify the firmware, or restore the firmware.'))
      .toBe('Verify the firmware, or restore the firmware on a Windows computer.');
    const once = restoreElsewhere('Restore the WVU firmware.');
    expect(restoreElsewhere(once)).toBe(once);
    expect(restoreElsewhere('Verify the firmware before recording.')).toBe('Verify the firmware before recording.');
  });

  const tables: Record<string, Record<string, PlainMessage>> = {
    CONNECTION_FAILURE_MESSAGES,
    FAULT_ORIGIN_MESSAGES,
    FIRMWARE_FAILURE_MESSAGES,
    ARDUINO_TOOLS_FAILURE_MESSAGES
  };
  for (const [table, messages] of Object.entries(tables)) {
    it(`never offers Restore or Repair for any message in ${table}`, () => {
      for (const [category, message] of Object.entries(messages)) {
        const banner = withoutFirmwareTools({ id: category, severity: 'error', ...message });
        expect(banner?.nextAction, category).not.toBe('restore_firmware');
        expect(banner?.nextAction, category).not.toBe('repair_arduino_tools');
        expect(banner?.secondary, category).toBeUndefined();
        expect(restoreIsPlaced(banner?.sentence ?? ''), `${category}: ${banner?.sentence}`).toBe(true);
        expect(banner?.sentence, category).not.toMatch(/Repair the Arduino tools/);
      }
    });
  }

  const boardInput: BoardStatusInput = { selectedPort: '/dev/cu.usbmodem1101', compatibility: 'verification_failed', firmwareReady: false, checking: false, firmwareJobActive: false };

  it('asks to verify after a restore elsewhere, in the Board card', () => {
    for (const lastFailureCategory of ['protocol_verification_failed', 'older_wvu_firmware', 'newer_wvu_firmware', 'compile_failed', 'arduino_cli_missing']) {
      const status = boardStatus({ ...boardInput, lastFailureCategory, restoreAvailable: false });
      expect(status.action, lastFailureCategory).toBe('verify');
      expect(restoreIsPlaced(status.hint), status.hint).toBe(true);
    }
    // Windows keeps Restore.
    expect(boardStatus({ ...boardInput, lastFailureCategory: 'older_wvu_firmware' }).action).toBe('restore');
  });

  it('offers Verify Firmware in the banner for a board without the WVU firmware', () => {
    const input: ProblemInput = {
      sessionState: 'Disconnected',
      active: false,
      fault: { simulatorSession: false, recordingRan: false, source: 'hardware' },
      arduinoTools: { state: 'unavailable', problem: '', repairable: false },
      board: { source: 'hardware', selectedPort: '/dev/cu.usbmodem1101', firmwareReady: false, compatibility: 'wvu_protocol_incompatible', firmwareJobActive: false },
      restoreAvailable: false
    };
    const banner = problemBanner(input);
    expect(banner?.headline).toBe('No WVU firmware detected on /dev/cu.usbmodem1101');
    expect(banner?.nextAction).toBe('verify_firmware');
    expect(banner?.secondary).toBeUndefined();
    expect(banner?.sentence).toContain('Restore the WVU firmware on a Windows computer');
    // Missing tools are not a problem in a version that includes none.
    expect(problemBanner({ ...input, board: { ...input.board, firmwareReady: true } })).toBeUndefined();
    // Windows keeps Restore, with Verify again beside it.
    expect(problemBanner({ ...input, restoreAvailable: undefined })?.nextAction).toBe('restore_firmware');
  });

  it('names verifying, not restoring, in the readiness checklist', () => {
    const input: ChecklistInput = {
      source: 'hardware', selectedPort: '/dev/cu.usbmodem1101', firmwareReady: false, blockingFault: false,
      labName: 'General Analog', acknowledgementSatisfied: true, projectFolder: '/Users/student/Documents/BMEG 420L'
    };
    const firmware = (extra: Partial<ChecklistInput>) =>
      readinessChecklist({ ...input, ...extra }).find((item) => item.id === 'firmware')?.detail;
    expect(firmware({ restoreAvailable: false })).toBe('verify the firmware');
    expect(firmware({ restoreAvailable: false, firmwareMismatch: 'older' })).toBe('restore on a Windows computer, then verify');
    expect(firmware({ restoreAvailable: false, firmwareMismatch: 'newer' })).toBe('update this app');
    expect(firmware({})).toBe('verify or restore');
  });

  it('previews nested Output folders with the Mac’s separator', () => {
    expect(effectiveRecordingFolder('/Users/student/Documents/BMEG 420L', 'Lab6\\Trial1', '/'))
      .toBe('/Users/student/Documents/BMEG 420L/Lab6/Trial1');
    expect(effectiveRecordingFolder('/Users/student/Documents/BMEG 420L/', './Lab6//Trial1/', '/'))
      .toBe('/Users/student/Documents/BMEG 420L/Lab6/Trial1');
    expect(effectiveRecordingFolder('/Users/student/Documents/BMEG 420L', ' ', '/'))
      .toBe('/Users/student/Documents/BMEG 420L');
    // Windows still shows the Output folder as typed.
    expect(effectiveRecordingFolder('C:\\BMEG 420L', 'Lab6/Trial1')).toBe('C:\\BMEG 420L\\Lab6/Trial1');
  });
});
