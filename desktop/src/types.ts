export interface ArmConfig {
  configPath: string;
  codeRoot: string;
  rulesRepoPath: string;
  composedPath: string;
  activeProfile: string;
  debounceMs: number;
  ipcPort: number;
  autoPush: boolean;
  syncIntervalSec: number;
  remoteFetchIntervalSec: number;
  harnessMdPath: string;
  agentWorkspaceRoot: string;
  syncRepos: string[];
  hostnameMap: Record<string, string>;
}

export interface RepoStatus {
  name: string;
  role: "canonical" | "org-wrapper" | "personal" | "product" | "custom" | string;
  path: string;
  remoteUrl: string;
  branch: string;
  head: string;
  headFull: string;
  nearestTag: string;
  remoteHead: string;
  remoteHeadFull: string;
  remoteTag: string;
  ahead: number;
  behind: number;
  dirty: boolean;
  dirtyFiles: string[];
  locked: boolean;
  state: string;
  lastFetchAt: string;
  lastPushAt: string;
  lastError: string;
}

export interface GuardCommit {
  sha: string;
  author: string;
  date: string;
  subject: string;
}

export interface GuardFinding {
  severity: string;
  category: string;
  file: string;
  line: number;
  snippet: string;
  reason: string;
}

export interface GuardReport {
  repoPath: string;
  role: string;
  baseRef: string;
  targetRef: string;
  status: "clean" | "pass" | "blocked" | "no-upstream" | "error" | string;
  incomingCount: number;
  commits: GuardCommit[];
  diffStat: string;
  diffSummary: string;
  diffPreview: string;
  guardPresenceOk: boolean;
  findings: GuardFinding[];
  error: string;
}

export interface RuleFileRef {
  name: string;
  path: string;
  kind: "always-on" | "local-rule" | "harness-md" | string;
  exists: boolean;
}

export interface HarnessEntry {
  name: string;
  configuredInHarnessMd: boolean;
  isPrimaryBlock: boolean;
  alwaysOnRulesRaw: string;
  alwaysOnRulesPath: string;
  alwaysOnRulesExists: boolean;
  localRulesDirRaw: string;
  localRulesDir: string;
  localRulesDirExists: boolean;
  ruleFiles: RuleFileRef[];
  skillsDiscoveryRootRaw: string;
  skillsDiscoveryRoot: string;
  skillsDiscoveryRootExists: boolean;
  skillsExcluded: string[];
  skillsInstall: string;
  chatFileLinks: string;
  syncedSha: string;
  syncedLabel: string;
  syncedAt: string;
  driftState: "in-sync" | "behind" | "ahead-or-diverged" | "unconfigured" | "unknown" | string;
  commitsBehind: number;
}

export interface SkillSpec {
  name: string;
  source: "canonical" | "personal" | string;
  catalogStatus: string;
  triggers: string;
  notes: string;
  description: string;
  sourceDir: string;
  skillMdPath: string;
  hasSkillMd: boolean;
}

export interface HarnessSkillAudit {
  harness: string;
  skill: string;
  state: "linked" | "copied" | "missing" | "broken" | "wrong-target" | "excluded" | "deprecated" | "personal-local" | "no-root" | string;
  installedPath: string;
  actualTarget: string;
  expectedTarget: string;
}

export interface RulePage {
  label: string;
  path: string;
  children: RulePage[];
}

export interface RuleLayer {
  id: string;
  title: string;
  place: string;
  detail: string;
  path: string;
  present: boolean;
  pages: RulePage[];
}

export interface UtilityEntry {
  name: string;
  path: string;
  sizeBytes: number;
  fileCount: number;
  binaries: string[];
}

export interface ScratchBucket {
  name: string;
  path: string;
  isDir: boolean;
  sizeBytes: number;
  fileCount: number;
  ageDays: number;
  modifiedAt: string;
}

export interface SessionEntry {
  chatId: string;
  path: string;
  hasPlanStack: boolean;
  hasContext: boolean;
  planStackPreview: string;
  contextPreview: string;
  updatedAt: string;
}

export interface SpillRootEntry {
  harness: string;
  spillRoot: string;
  note: string;
}

export interface WorkspaceStatus {
  rootPath: string;
  rootExists: boolean;
  linkPath: string;
  linkExists: boolean;
  linkIsJunction: boolean;
  linkTarget: string;
  linkHealthy: boolean;
  utilities: UtilityEntry[];
  scratchBuckets: ScratchBucket[];
  totalScratchBytes: number;
  totalScratchFiles: number;
  sessions: SessionEntry[];
  totalSessionCount: number;
  harnessRegistryPath: string;
  harnessRegistryExists: boolean;
  spillRoots: SpillRootEntry[];
}

export interface PrereqCheck {
  id: string;
  title: string;
  status: "ok" | "warn" | "missing" | string;
  detail: string;
}

export interface ExpectedMcpItem {
  name: string;
  layer: string;
  status: string;
}

export interface PrereqSummary {
  checks: PrereqCheck[];
  expectedMcps: ExpectedMcpItem[];
}

export interface StatusSnapshot {
  seq: number;
  hostname: string;
  lastRefreshAt: string;
  watchStatus: string;
  dirty: boolean;
  lastError: string;
  stateFilePath: string;
  config: ArmConfig;
  repos: RepoStatus[];
  harnesses: HarnessEntry[];
  skills: SkillSpec[];
  matrix: HarnessSkillAudit[];
  layers: RuleLayer[];
  workspace: WorkspaceStatus;
  prereqs: PrereqSummary;
}

export interface EngineInfo {
  name: string;
  version: string;
  apiVersion: number;
  pid: number;
  pipe: string;
  httpPort: number;
  stateDir: string;
  exePath: string;
  startedAt: string;
  seq: number;
  watchStatus: string;
  tgcRegion: boolean;
}

export interface EngineBootstrapStatus {
  running: boolean;
  started: boolean;
  path?: string | null;
  info?: EngineInfo | null;
  error?: string | null;
}

export interface DevCentrStatus {
  installed: boolean;
  path?: string | null;
  protocol: boolean;
}

export interface SyncActionResult {
  harness: string;
  ok: boolean;
  dryRun: boolean;
  linked: string[];
  repaired: string[];
  skippedExcluded: string[];
  preservedLocal: string[];
  errors: string[];
  stampedSha: string;
  stampedLabel: string;
  stampedAt: string;
}

export interface PullResult {
  ok: boolean;
  blocked: boolean;
  message: string;
  repo: RepoStatus;
  guard: GuardReport;
}

export interface ScratchCleanResult {
  ok: boolean;
  dryRun: boolean;
  olderThanDays: number;
  removed: string[];
  freedBytes: number;
  errors: string[];
}

export interface BootstrapResult {
  outputPath: string;
  codeRoot?: string;
  canonicalRepo?: string;
  personalRepo?: string;
  orgRepos?: string[];
  generatedAt?: string;
  byteCount?: number;
  exists?: boolean;
  content: string;
  installPrompt?: string;
}

export interface InstallPromptResult {
  workspace: string;
  codeRoot: string;
  bootstrapPath: string;
  prompt: string;
}

export interface MountEntry {
  slot: string;
  linkPath: string;
  targetPath: string;
  mode: string;
  ok: boolean;
  error: string;
}

export interface MountResult {
  ok: boolean;
  mounted: boolean;
  workspace: string;
  mountDir: string;
  manifestPath: string;
  mode: string;
  gitignoreAction: string;
  ignoredByGit: boolean;
  updatedAt: string;
  entries: MountEntry[];
  errors: string[];
}

export interface HarnessRulesInspect {
  harness: string;
  targetPath: string;
  detectedConvention: string;
  exists: boolean;
  readable: boolean;
  writable: boolean;
  hasManagedBlock: boolean;
  hasUserCustomizations: boolean;
  beforeContent: string;
  beforeSha256: string;
  managedBlockTemplate: string;
  warnings: string[];
  error: string;
}

export interface HarnessRulesDiff extends HarnessRulesInspect {
  mode: string;
  proposedContent: string;
  proposedSha256: string;
  unifiedDiff: string;
  changed: boolean;
}

export interface HarnessRulesApply {
  ok: boolean;
  dryRun: boolean;
  verified: boolean;
  harness: string;
  targetPath: string;
  mode: string;
  backupPath: string;
  beforeSha256: string;
  afterSha256: string;
  afterContent: string;
  unifiedDiff: string;
  error: string;
  message: string;
}

export type ViewId = "overview" | "harnesses" | "rules" | "skills" | "workspace" | "themes" | "settings";
