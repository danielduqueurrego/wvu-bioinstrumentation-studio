import { describe, expect, it } from 'vitest';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';

const configPath = resolve(process.cwd(), 'src-tauri', 'tauri.conf.json');
const config = JSON.parse(readFileSync(configPath, 'utf8')) as {
  mainBinaryName?: string;
  build: { devUrl?: string; frontendDist?: string; beforeBuildCommand?: string };
  app?: { security?: { csp?: string | null } };
  bundle: {
    publisher?: string;
    copyright?: string;
    homepage?: string;
    shortDescription?: string;
    longDescription?: string;
    licenseFile?: string;
    targets?: string | string[];
    resources?: string[];
    windows?: { wix?: { upgradeCode?: string }; nsis?: { installMode?: string; template?: string } };
  };
};

// Tauri merges tauri.macos.conf.json over tauri.conf.json (JSON Merge Patch:
// an array replaces the whole array) when it builds for macOS.
const macosConfigPath = resolve(dirname(configPath), 'tauri.macos.conf.json');
const macosConfig = JSON.parse(readFileSync(macosConfigPath, 'utf8')) as Record<string, unknown> & {
  bundle: {
    targets?: string[];
    resources?: string[];
    macOS?: { minimumSystemVersion?: string };
  };
};

const PUBLISHER = 'West Virginia University Department of Chemical and Biomedical Engineering';

describe('production Tauri frontend configuration', () => {
  it('uses a local bundled frontend distribution instead of the development URL', () => {
    expect(config.build.devUrl).toMatch(/^http:\/\/localhost:/);
    expect(config.build.frontendDist).toBeTypeOf('string');
    expect(config.build.frontendDist).not.toMatch(/^https?:\/\//i);
    expect(config.build.beforeBuildCommand).toBe('npm run build');

    const frontendDist = resolve(dirname(configPath), config.build.frontendDist!);
    expect(existsSync(frontendDist)).toBe(true);
    expect(existsSync(resolve(frontendDist, 'index.html'))).toBe(true);
  });

  it('opens a centred window that fits a 1366×768 lab PC, title bar and taskbar included', () => {
    const window = (config.app as { windows?: Array<Record<string, number | boolean>> } | undefined)?.windows?.[0];
    expect(window).toMatchObject({ width: 1280, height: 680, minWidth: 960, minHeight: 600, center: true });
  });

  it('declares the Tauri application binary explicitly', () => {
    expect(config.mainBinaryName).toBe('wvu_bioinstrumentation_studio');
  });

  it('names the publisher and copyright holder in the installers', () => {
    expect(config.bundle.publisher).toBe(PUBLISHER);
    expect(config.bundle.copyright).toBe(`Copyright 2026 ${PUBLISHER}`);
    expect(config.bundle.homepage).toBe('https://github.com/danielduqueurrego/wvu-bioinstrumentation-studio');
    // Package metadata only: Tauri CLI 2.11.4's NSIS and WiX templates do not
    // display these descriptions, and the EXE FileDescription is productName.
    expect(config.bundle.shortDescription).toContain('not a medical device');
    expect(config.bundle.longDescription).toContain('Teaching use only');
    expect(config.bundle.longDescription).toContain('not a medical device');
  });

  it('pins the MSI upgrade code so later MSIs keep upgrading earlier ones', () => {
    // The value `tauri inspect wix-upgrade-code` derives from the product
    // name, which the published MSIs used. It must never change.
    expect(config.bundle.windows?.wix?.upgradeCode).toBe('6e489616-048c-5235-969f-11e68577b5d7');
  });

  it('builds the NSIS setup from the template that can upgrade 1.0.x installs', () => {
    // The Tauri CLI template plus fallbacks for "wvu", the publisher 1.0.x
    // used (src-tauri/nsis/README.md). The path is relative to src-tauri.
    const nsis = config.bundle.windows?.nsis;
    expect(nsis?.installMode).toBe('perMachine');
    expect(nsis?.template).toBe('nsis/installer.nsi');
    const template = readFileSync(resolve(dirname(configPath), nsis!.template!), 'utf8');
    expect(template).toContain('!define LEGACY_MANUFACTURER "wvu"');
    // The failed read of the new publisher key sets the sticky error flag;
    // without this reset a successful 1.0.x uninstall reports "Unable to
    // uninstall". The upstream ClearErrors is not followed by this read.
    expect(template).toMatch(/^[ \t]*ClearErrors\r?\n[ \t]*ReadRegStr \$R1 SHCTX "\$\{UNINSTKEY\}" "UninstallString"\r?$/m);
  });

  it('installs the license and notice beside the app without an "I Agree" page', () => {
    // A licenseFile would add a license-acceptance page to both installers.
    expect(config.bundle).not.toHaveProperty('licenseFile');
    expect(config.bundle.resources).toEqual(
      expect.arrayContaining(['resources/licenses/LICENSE.txt', 'resources/licenses/NOTICE.txt'])
    );
    // Tracked notices only: arduino-runtime.zip is not in Git.
    for (const resource of (config.bundle.resources ?? []).filter((path) => path.startsWith('resources/licenses/'))) {
      expect(existsSync(resolve(dirname(configPath), resource)), resource).toBe(true);
    }
  });

  it('builds the Windows setup with the offline Arduino runtime', () => {
    // The release script adds the MSI with --bundles msi.
    expect(config.bundle.targets).toBe('nsis');
    expect(config.bundle.resources).toEqual(
      expect.arrayContaining(['resources/arduino-runtime.zip', 'resources/arduino-runtime-manifest.json'])
    );
  });

  it('uses a restrictive production content-security policy', () => {
    const csp = config.app?.security?.csp;
    expect(csp).toContain("default-src 'self'");
    expect(csp).toContain("connect-src 'self' ipc: http://ipc.localhost");
    expect(csp).not.toContain("script-src *");
    // The asset protocol is not enabled or used, so images come only from
    // the bundle or inline data.
    expect(csp).toContain("img-src 'self' data:;");
    expect(csp).not.toContain('asset:');
  });

  it('grants only the dialog commands the frontend uses', () => {
    // open (Project folder, lab import), save (lab export), and confirm,
    // which plugin-dialog 2.x sends as its `message` command.
    const capability = JSON.parse(
      readFileSync(resolve(dirname(configPath), 'capabilities', 'default.json'), 'utf8')
    ) as { permissions: string[] };
    const dialog = capability.permissions.filter((permission) => permission.startsWith('dialog:'));
    expect(dialog.sort()).toEqual(['dialog:allow-message', 'dialog:allow-open', 'dialog:allow-save']);
  });

  it('never uses the browser dialogs that plugin-dialog replaces', () => {
    // plugin-dialog's init script turns window.confirm into an async function
    // that sends an unregistered command: its Promise is always truthy, so
    // `if (!window.confirm(...)) return;` would never cancel. Use the
    // plugin's confirm/message instead.
    const offenders: string[] = [];
    const visit = (folder: string) => {
      for (const entry of readdirSync(folder, { withFileTypes: true })) {
        const path = resolve(folder, entry.name);
        if (entry.isDirectory()) visit(path);
        else if (/\.(svelte|ts)$/.test(entry.name) && !/\.test\.ts$/.test(entry.name)) {
          // A bare confirm( is the plugin's, imported; alert( and prompt( have no import.
          const text = readFileSync(path, 'utf8');
          if (/\b(?:window|globalThis|self)\.(?:alert|confirm|prompt)\s*\(|(?<![\w.$])(?:alert|prompt)\s*\(/.test(text)) offenders.push(path);
        }
      }
    };
    visit(resolve(process.cwd(), 'src'));
    expect(offenders).toEqual([]);
  });
});

describe('macOS Tauri configuration', () => {
  it('changes only how the app is bundled', () => {
    // Version, identifier, window, security policy and frontend all come
    // from tauri.conf.json, so the two platforms cannot drift apart.
    expect(Object.keys(macosConfig).filter((key) => key !== '$schema')).toEqual(['bundle']);
  });

  it('builds an app and a disk image', () => {
    expect(macosConfig.bundle.targets).toEqual(['app', 'dmg']);
    expect(macosConfig.bundle.macOS?.minimumSystemVersion).toBe('13.0');
  });

  it('ships the license and notice but no Arduino runtime or its notices', () => {
    // The Mac version has no Restore WVU Firmware, so it bundles no
    // third-party tools (and so none of their license texts).
    const resources = macosConfig.bundle.resources ?? [];
    expect(resources).toEqual(['resources/licenses/LICENSE.txt', 'resources/licenses/NOTICE.txt']);
    for (const resource of resources) {
      expect(existsSync(resolve(dirname(configPath), resource)), resource).toBe(true);
    }
  });

  it('explains each folder permission macOS asks the student for', () => {
    // Tauri merges src-tauri/Info.plist into the app's Info.plist. macOS
    // asks before the app first writes to Documents, which is at startup.
    const plist = readFileSync(resolve(dirname(configPath), 'Info.plist'), 'utf8');
    for (const key of [
      'NSDocumentsFolderUsageDescription',
      'NSDesktopFolderUsageDescription',
      'NSDownloadsFolderUsageDescription',
      'NSRemovableVolumesUsageDescription',
      'NSNetworkVolumesUsageDescription'
    ]) {
      expect(plist).toMatch(new RegExp(`<key>${key}</key>\\s*<string>[^<]+</string>`));
    }
  });
});
