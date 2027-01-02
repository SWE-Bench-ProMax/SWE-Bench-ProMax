#!/bin/bash
set -euo pipefail
# Combined SWE-Bench-ProMax V2.1 audit suite for CherryHQ__cherry-studio-13587 (Part 1 + Part 2)
TMPD="$(mktemp -d /tmp/promax_v21_chain_XXXXXX)"
trap 'rm -rf "$TMPD"' EXIT
cat > "$TMPD/part1.sh" <<'__PROMAX_PART1_EOF__'
#!/bin/bash
set -euo pipefail
cd /testbed

# Preserve runtime paths captured when the image was built (copied from eval_script.sh).
for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    if [ -d "$extra" ]; then
        export PATH="$extra:$PATH"
    fi
done

TEST_REL="src/main/services/__tests__/ConfigManagerDataDir.promax_v21.test.ts"
mkdir -p src/main/services/__tests__
trap 'rm -f "$TEST_REL"' EXIT

cat > "$TEST_REL" <<'PROMAX_TEST_EOF'
/**
 * Enhanced check (black-box): `config.json` must live under `userData/Data/`
 * so that it is captured by backups, and an existing legacy `userData/config.json`
 * must migrate there automatically even when the `Data` directory does not exist yet.
 *
 * Only public behaviour is exercised: construct ConfigManager with `app.getPath('userData')`
 * pointed at a throwaway directory, then look at where config.json ends up on disk.
 */
import { app } from 'electron'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

// The shared main-process setup replaces several node builtins / electron-store with
// mocks; restore real fs/path/fs-extra for this file and use a tiny file-backed store stub
// whose write location is decided solely by the `cwd` the implementation passes in.
vi.mock('node:fs', async () => {
  const actual: any = await vi.importActual('node:fs')
  return { ...actual, default: actual.default ?? actual }
})
vi.mock('fs', async () => {
  const actual: any = await vi.importActual('node:fs')
  return { ...actual, default: actual.default ?? actual }
})
vi.mock('node:path', async () => {
  const actual: any = await vi.importActual('node:path')
  return { ...actual, default: actual.default ?? actual }
})
vi.mock('path', async () => {
  const actual: any = await vi.importActual('node:path')
  return { ...actual, default: actual.default ?? actual }
})
vi.mock('fs-extra', async () => {
  const actual: any = await vi.importActual('fs-extra')
  return { ...actual, default: actual.default ?? actual }
})
vi.mock('electron-store', async () => {
  const realFs: any = await vi.importActual('node:fs')
  const realPath: any = await vi.importActual('node:path')

  class FileBackedStore {
    private file: string
    private data: Record<string, any> = {}

    constructor(options?: { cwd?: string; name?: string }) {
      const userDataDir = app.getPath('userData')
      const cwd = options?.cwd
        ? (realPath.isAbsolute(options.cwd) ? options.cwd : realPath.join(userDataDir, options.cwd))
        : userDataDir
      this.file = realPath.join(cwd, `${options?.name ?? 'config'}.json`)
      try {
        this.data = JSON.parse(realFs.readFileSync(this.file, 'utf-8'))
      } catch {
        this.data = {}
      }
    }

    get(key: string, defaultValue?: unknown) {
      return this.data[key] === undefined ? defaultValue : this.data[key]
    }
    set(key: string, value: unknown) {
      this.data[key] = value
      this.flush()
    }
    delete(key: string) {
      delete this.data[key]
      this.flush()
    }
    clear() {
      this.data = {}
      this.flush()
    }
    has(key: string) {
      return this.data[key] !== undefined
    }
    get store() {
      return this.data
    }

    private flush() {
      realFs.mkdirSync(realPath.dirname(this.file), { recursive: true })
      realFs.writeFileSync(this.file, JSON.stringify(this.data))
    }
  }

  return { default: FileBackedStore }
})

const realFs = await vi.importActual<typeof import('node:fs')>('node:fs')
const realPath = await vi.importActual<typeof import('node:path')>('node:path')

function freshUserDataDir(): string {
  // NOTE: os.tmpdir() is mocked away by the shared setup, so use /tmp directly.
  return realFs.mkdtempSync(realPath.join('/tmp', 'promax-cfg-'))
}

async function newConfigManager() {
  vi.resetModules()
  const mod: any = await import('../ConfigManager')
  const Ctor = mod.ConfigManager ?? mod.default
  return new Ctor()
}

describe('ConfigManager stores config.json inside the Data directory (promax v2.1)', () => {
  let userData: string

  beforeEach(() => {
    userData = freshUserDataDir()
    vi.spyOn(app, 'getPath').mockImplementation(((name: string) =>
      name === 'userData' ? userData : realPath.join(userData, String(name))) as any)
    ;(app as any).getLocale = vi.fn(() => 'en-US')
  })

  afterEach(() => {
    if (userData) {
      realFs.rmSync(userData, { recursive: true, force: true })
    }
  })

  it('migrates a legacy userData/config.json into Data/config.json even when Data does not exist yet', async () => {
    const legacy = realPath.join(userData, 'config.json')
    realFs.writeFileSync(legacy, JSON.stringify({ language: 'zh-CN' }))
    expect(realFs.existsSync(realPath.join(userData, 'Data'))).toBe(false)

    const configManager = await newConfigManager()

    // Trigger store access first so both eager-constructor and lazy-init ConfigManager migrate.
    expect(configManager.getLanguage()).toBe('zh-CN')
    const migrated = realPath.join(userData, 'Data', 'config.json')
    expect(realFs.existsSync(migrated)).toBe(true)
    expect(JSON.parse(realFs.readFileSync(migrated, 'utf-8')).language).toBe('zh-CN')
  })

  it('writes settings to Data/config.json on a fresh installation', async () => {
    const configManager = await newConfigManager()
    configManager.setLanguage('zh-CN')

    const inDataDir = realPath.join(userData, 'Data', 'config.json')
    expect(realFs.existsSync(inDataDir)).toBe(true)
    expect(JSON.parse(realFs.readFileSync(inDataDir, 'utf-8')).language).toBe('zh-CN')
    expect(realFs.existsSync(realPath.join(userData, 'config.json'))).toBe(false)
  })
})
PROMAX_TEST_EOF

set +e
pnpm test:main -- "$TEST_REL"
exit_code=$?
set -e

rm -f "$TEST_REL"

echo "OMNIGRIL_EXIT_CODE=${exit_code}"
exit $exit_code
__PROMAX_PART1_EOF__
cat > "$TMPD/part2.sh" <<'__PROMAX_PART2_EOF__'
#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: CherryHQ__cherry-studio-13587 (TS)
# Verifies importing src/main/index.ts when app.requestSingleInstanceLock() returns false
# does NOT modify live userData directories or delete .restore directories, and does NOT
# enter the primary-instance startup branch (whenReady).
set -euo pipefail
cd /testbed

for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done

CREATED_DIR=0
if [ ! -d /testbed/src/main/__tests__ ]; then
    mkdir -p /testbed/src/main/__tests__
    CREATED_DIR=1
fi
TEST_REL="src/main/__tests__/SingleInstanceRestoreGuard.promax_r2.test.ts"
cleanup() {
    rm -f "/testbed/$TEST_REL"
    [ "$CREATED_DIR" -eq 1 ] && rmdir /testbed/src/main/__tests__ 2>/dev/null || true
}
trap cleanup EXIT

cat > "/testbed/$TEST_REL" <<'EOF_TS'
import { afterEach, describe, expect, it, vi } from 'vitest'

let fakeUserData = '/tmp'
let whenReadyMock = vi.fn(() => new Promise(() => {}))

vi.mock('node:fs', async () => {
  const actual: any = await vi.importActual('node:fs')
  return { ...actual, default: actual.default ?? actual }
})
vi.mock('fs', async () => {
  const actual: any = await vi.importActual('node:fs')
  return { ...actual, default: actual.default ?? actual }
})
vi.mock('node:path', async () => {
  const actual: any = await vi.importActual('node:path')
  return { ...actual, default: actual.default ?? actual }
})
vi.mock('path', async () => {
  const actual: any = await vi.importActual('node:path')
  return { ...actual, default: actual.default ?? actual }
})
vi.mock('fs-extra', async () => {
  const actual: any = await vi.importActual('fs-extra')
  return { ...actual, default: actual.default ?? actual }
})

vi.mock('electron', async () => {
  const p: any = await vi.importActual('node:path')
  const app = {
    getPath: vi.fn((name: string) => (name === 'userData' ? fakeUserData : p.join(fakeUserData, `__path_${name}`))),
    getAppPath: vi.fn(() => p.join(fakeUserData, '__app')),
    getName: vi.fn(() => 'CherryStudio'),
    getVersion: vi.fn(() => '1.0.0'),
    isPackaged: false,
    requestSingleInstanceLock: vi.fn(() => false),
    quit: vi.fn(),
    exit: vi.fn(),
    whenReady: (...args: any[]) => (whenReadyMock as any)(...args),
    on: vi.fn(),
    once: vi.fn(),
    setPath: vi.fn(),
    setAppUserModelId: vi.fn(),
    disableHardwareAcceleration: vi.fn(),
    commandLine: { appendSwitch: vi.fn() },
    setAsDefaultProtocolClient: vi.fn(),
    dock: { show: vi.fn(), hide: vi.fn() }
  }
  return {
    app,
    crashReporter: { start: vi.fn() },
    BrowserWindow: vi.fn(),
    ipcMain: { handle: vi.fn(), on: vi.fn() },
    session: { defaultSession: { webRequest: { onHeadersReceived: vi.fn() } } },
    shell: { openExternal: vi.fn() },
    dialog: { showErrorBox: vi.fn() },
    nativeTheme: { on: vi.fn(), shouldUseDarkColors: false },
    protocol: { registerSchemesAsPrivileged: vi.fn() },
    Menu: { setApplicationMenu: vi.fn(), buildFromTemplate: vi.fn() },
    Tray: vi.fn(),
    globalShortcut: { register: vi.fn(), unregisterAll: vi.fn() },
    powerMonitor: { on: vi.fn() },
    net: { fetch: vi.fn() },
    default: { app }
  }
})

vi.mock('../bootstrap', () => ({}))
vi.mock('@electron-toolkit/utils', () => ({
  electronApp: { setAppUserModelId: vi.fn() },
  optimizer: { watchWindowShortcuts: vi.fn() }
}))
vi.mock('@main/utils/windowUtil', () => ({ replaceDevtoolsFont: vi.fn() }))
vi.mock('electron-devtools-installer', () => ({
  default: vi.fn(),
  REACT_DEVELOPER_TOOLS: 'react',
  REDUX_DEVTOOLS: 'redux'
}))
vi.mock('@logger', () => ({
  loggerService: {
    withContext: () => ({ info: vi.fn(), warn: vi.fn(), error: vi.fn(), debug: vi.fn() }),
    init: vi.fn()
  }
}))
vi.mock('../ipc', () => ({ registerIpc: vi.fn() }))
vi.mock('../services/agents', () => ({ agentService: {} }))
vi.mock('../services/AnalyticsService', () => ({ analyticsService: {} }))
vi.mock('../services/ApiServerService', () => ({ apiServerService: {} }))
vi.mock('../services/AppMenuService', () => ({ appMenuService: {} }))
vi.mock('../services/ConfigManager', () => {
  const cfg = new Proxy(
    {},
    {
      get: (_t, prop) => {
        if (prop === 'getDisableHardwareAcceleration' || prop === 'getEnableDataCollection') return vi.fn(() => false)
        return vi.fn()
      }
    }
  )
  return { configManager: cfg }
})
vi.mock('../services/lanTransfer', () => ({ lanTransferClientService: {} }))
vi.mock('../services/MCPService', () => ({ default: {} }))
vi.mock('../services/LocalTransferService', () => ({ localTransferService: {} }))
vi.mock('../services/OpenClawService', () => ({ openClawService: {} }))
vi.mock('../services/NodeTraceService', () => ({ nodeTraceService: {} }))
vi.mock('../services/PowerMonitorService', () => ({ default: {} }))
vi.mock('../services/ProtocolClient', () => ({
  CHERRY_STUDIO_PROTOCOL: 'cherrystudio',
  handleProtocolUrl: vi.fn(),
  registerProtocolClient: vi.fn(),
  setupAppImageDeepLink: vi.fn()
}))
vi.mock('../services/SelectionService', () => ({ default: {}, initSelectionService: vi.fn() }))
vi.mock('../services/ShortcutService', () => ({ registerShortcuts: vi.fn() }))
vi.mock('../services/TrayService', () => ({ TrayService: { getInstance: vi.fn() } }))
vi.mock('../services/VersionService', () => ({ versionService: {} }))
vi.mock('../services/WindowService', () => ({ windowService: { createMainWindow: vi.fn() } }))
vi.mock('../services/WebviewService', () => ({ initWebviewHotkeys: vi.fn() }))
vi.mock('../utils', async () => {
  const actual: any = await vi.importActual('../utils')
  return { ...actual, runAsyncFunction: vi.fn() }
})
vi.mock('../services/OvmsManager', () => ({ isOvmsSupported: vi.fn(() => false) }))

const realFs = await vi.importActual<typeof import('node:fs')>('node:fs')
const realPath = await vi.importActual<typeof import('node:path')>('node:path')

describe('Promax R2: single-instance lock guards pending restore', () => {
  let tmpDir: string | null = null

  afterEach(() => {
    vi.restoreAllMocks()
    if (tmpDir) {
      realFs.rmSync(tmpDir, { recursive: true, force: true })
      tmpDir = null
    }
  })

  it('does not touch live or .restore directories when requestSingleInstanceLock() returns false', async () => {
    tmpDir = realFs.mkdtempSync(realPath.join('/tmp', 'promax-r2-cherry-'))
    fakeUserData = tmpDir
    whenReadyMock = vi.fn(() => new Promise(() => {}))

    for (const dir of ['IndexedDB', 'Local Storage', 'Data']) {
      realFs.mkdirSync(realPath.join(tmpDir, dir), { recursive: true })
      realFs.writeFileSync(realPath.join(tmpDir, dir, 'live.txt'), 'old')
      realFs.mkdirSync(realPath.join(tmpDir, `${dir}.restore`), { recursive: true })
      realFs.writeFileSync(realPath.join(tmpDir, `${dir}.restore`, 'live.txt'), 'new')
    }

    const exitSentinel = new Error('PROMAX_SINGLE_INSTANCE_EXIT')
    vi.spyOn(process, 'exit').mockImplementation((() => {
      throw exitSentinel
    }) as any)

    vi.resetModules()
    try {
      await import('../index')
    } catch (err) {
      if (err !== exitSentinel) throw err
    }

    expect(whenReadyMock).not.toHaveBeenCalled()

    for (const dir of ['IndexedDB', 'Local Storage', 'Data']) {
      expect(realFs.readFileSync(realPath.join(tmpDir, dir, 'live.txt'), 'utf-8')).toBe('old')
      expect(realFs.readFileSync(realPath.join(tmpDir, `${dir}.restore`, 'live.txt'), 'utf-8')).toBe('new')
    }
  })
})
EOF_TS

set +e
pnpm test:main -- "$TEST_REL"
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"
__PROMAX_PART2_EOF__
chmod +x "$TMPD/part1.sh" "$TMPD/part2.sh"
bash "$TMPD/part1.sh"
bash "$TMPD/part2.sh"
