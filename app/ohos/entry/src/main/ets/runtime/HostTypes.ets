// Local type declarations for the removed native host (kept for compile-time shapes).
export interface HostOptions {
  runtimeRoot: string;
  guestRoot: string;
  dshHome: string;
  workspaceRoots: string[];
  cacheDir: string;
  nativeLibraryDir: string;
  linuxDirectory: string;
  env: Record<string, string>;
  safeMode?: boolean;
}

export interface HostState {
  phase: 'idle' | 'starting' | 'running' | 'stopping' | 'exited' | 'error';
  consumed: boolean;
  baseUrl: string | null;
  token: string | null;
  exitCode: number | null;
  errorCode: string | null;
  errorMessage: string | null;
}

export interface HostEvent {
  kind: 'log' | 'ready' | 'exit' | 'error';
  stream?: 'stdout' | 'stderr' | 'system';
  line?: string;
  baseUrl?: string;
  token?: string;
  exitCode?: number;
  errorCode?: string;
  message?: string;
}

export interface HostLifecycleSnapshot {
  version: number; engineGeneration: number; ownerGeneration: number; revision: number;
  grantGeneration: number; nowMs: number; deadlineMs: number; drainAtMs: number;
  phase: number; available: number; foreground: number; clockFailed: number;
}

export interface HostPhoneSnapshot {
  available: boolean; foreground: boolean; engineId: string; bridgeGeneration: number; nowMs: number; ownerHash: string;
}
export interface HostPhoneKey { engineId: string; bridgeGeneration: number; requestId: string; executionNonce: string; }
