// Local-only host facade: the packaged HAP no longer bundles the Node/Linux runtime.
// Only opening app-private files for native media remains available.
import fs from '@ohos.file.fs';
import { RuntimeChannelError } from './RuntimeCore';

export interface WorkspaceGrantStatus { active: boolean; drained: boolean; writable: boolean; leases: number; generation: number; }

export interface NativeHostModule {
  workspaceGrant(operation: string, id: string, generation: number, fd?: number, writable?: boolean): WorkspaceGrantStatus;
  start(options: Object): void;
  phoneAttach(ownerHash: string, engine: number, owner: number): number;
  phoneSnapshot(): Object;
  phoneRetire(generation: number): boolean;
  phoneOperation(operation: string, key: Object, result?: string): string | boolean | null;
  lifecycleUpdate(operation: string, owner: number, grant: number, value: number): number;
  lifecycleSnapshot(): Object;
  stop(): void;
  getState(): Object;
  drainEvents(): Object[];
  openUserFile(root: string, relative: string): number;
}

export interface NativeRecoveryGate {
  prepare: () => Promise<void>;
  check: () => void;
  begin: () => Promise<string>;
  finish: (id: string, success: boolean) => Promise<void>;
}
let recovery: NativeRecoveryGate | null = null;
const unavailableMessage: string = '当前版本不随包提供本机运行时。';

const host: NativeHostModule = {
  workspaceGrant: (_operation: string, _id: string, _generation: number, _fd?: number, _writable?: boolean): WorkspaceGrantStatus =>
    ({ active: false, drained: true, writable: false, leases: 0, generation: 0 }),
  start: (_options: Object): void => { throw new RuntimeChannelError('ohos_native_unavailable', unavailableMessage); },
  phoneAttach: (_ownerHash: string, _engine: number, _owner: number): number => 0,
  phoneSnapshot: (): Object => ({ available: false, foreground: false, engineId: '', bridgeGeneration: 0, nowMs: 0, ownerHash: '' }),
  phoneRetire: (_generation: number): boolean => false,
  phoneOperation: (_operation: string, _key: Object, _result?: string): string | boolean | null => null,
  lifecycleUpdate: (_operation: string, _owner: number, _grant: number, _value: number): number => 0,
  lifecycleSnapshot: (): Object => ({ version: 0, engineGeneration: 0, ownerGeneration: 0, revision: 0, grantGeneration: 0,
    nowMs: 0, deadlineMs: 0, drainAtMs: 0, phase: 0, available: 0, foreground: 0, clockFailed: 0 }),
  stop: (): void => {},
  getState: (): Object => ({ phase: 'idle', consumed: false, baseUrl: null, token: null,
    exitCode: null, errorCode: null, errorMessage: null }),
  drainEvents: (): Object[] => [],
  openUserFile: (rootDir: string, relative: string): number => {
    const path: string = relative.length === 0 ? rootDir : rootDir + '/' + relative;
    const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    return file.fd;
  },
};

export function configureNativeRecovery(gate: NativeRecoveryGate): void {
  if (recovery !== null && recovery !== gate) throw new RuntimeChannelError('ohos_recovery_owner', '原生恢复门已配置，不能替换执行代际。');
  recovery = gate;
}
export function nativeHostTouched(): boolean { return false; }
export function peekNativeHost(): NativeHostModule | null { return null; }
export function nativeHostState(): Object {
  return host.getState();
}
export async function loadNativeHost(): Promise<NativeHostModule> {
  if (recovery !== null) recovery.check();
  return host;
}
