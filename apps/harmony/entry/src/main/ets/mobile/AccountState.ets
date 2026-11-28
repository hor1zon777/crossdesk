import { tr } from './Localization';

// 账号状态机（纯逻辑）：请求构造、响应处理、15 秒超时和 60 秒刷新调度。
// 协议与桌面端 account_state.h 一致；账号令牌只保存在内存和系统安全存储中，绝不写入日志。
export interface AccountDevice { id: string; name: string; platform: string; online: boolean; self: boolean; }
export interface AccountCredential { username: string; token: string; }
export interface AccountRequest {
  type: string; request_id: string; account_token?: string;
  username?: string; password?: string; bind_device?: boolean; client?: string; device_name?: string;
  unbind_device?: boolean; old_password?: string; new_password?: string; device_id?: string;
}
export interface AccountDeviceInfo { id?: string; name?: string; platform?: string; online?: boolean; self?: boolean; }
export interface AccountResponse {
  type: string; request_id?: string; status?: string; error_code?: string; retry_after?: number;
  username?: string; account_token?: string; device_bound?: boolean; logged_in?: boolean; devices?: AccountDeviceInfo[];
}
export interface AccountSnapshot {
  loaded: boolean; loggedIn: boolean; busy: boolean; refreshing: boolean; username: string;
  error: string; notice: string; retryAfter: number; devices: AccountDevice[];
}

const USERNAME_PATTERN: RegExp = /^[A-Za-z0-9_.@-]{3,32}$/;
const TOKEN_PATTERN: RegExp = /^[0-9a-f]{64}$/;
const SURROGATES: RegExp = /[\ud800-\udfff]/g;
const MAX_DEVICES: number = 200;

export function utf8Length(text: string): number {
  let length = 0;
  for (let i = 0; i < text.length; i++) {
    const code = text.charCodeAt(i);
    if (code < 0x80) length += 1;
    else if (code < 0x800) length += 2;
    else if (code >= 0xd800 && code <= 0xdbff && i + 1 < text.length &&
        text.charCodeAt(i + 1) >= 0xdc00 && text.charCodeAt(i + 1) <= 0xdfff) { length += 4; i++; }
    else length += 3;
  }
  return length;
}
export function validUsername(username: string): boolean { return USERNAME_PATTERN.test(username); }
export function validToken(token: string): boolean { return TOKEN_PATTERN.test(token); }
function validPassword(password: string): boolean {
  const length = utf8Length(password);
  return length >= 8 && length <= 128;
}
// 本地表单校验：返回与服务器一致的错误码；空字符串表示通过。
export function validateAccountForm(username: string, password: string, confirm: string, registration: boolean): string {
  if (!validUsername(username)) return 'INVALID_USERNAME';
  if (registration) {
    if (!validPassword(password)) return 'INVALID_PASSWORD';
    if (password !== confirm) return 'PASSWORD_MISMATCH';
  } else if (password.length === 0 || utf8Length(password) > 128) {
    // 登录时不泄露密码策略，只拦截空值和超长输入。
    return 'AUTHENTICATION_FAILED';
  }
  return '';
}
export function validatePasswordChange(current: string, next: string, confirm: string): string {
  if (current.length === 0 || utf8Length(current) > 128) return 'AUTHENTICATION_FAILED';
  if (!validPassword(next)) return 'INVALID_PASSWORD';
  if (next !== confirm) return 'PASSWORD_MISMATCH';
  return '';
}
// 服务器错误码或本地提示码对应的界面文案。
export function accountMessage(code: string): string {
  if (!code) return '';
  switch (code) {
    case 'INVALID_USERNAME': return tr("用户名须为 3–32 位字母、数字或 _ . @ -。");
    case 'INVALID_PASSWORD': return tr("密码长度须为 8–128 位。");
    case 'PASSWORD_MISMATCH': return tr("两次输入的密码不一致。");
    case 'ACCOUNT_EXISTS': return tr("该用户名已被注册。");
    case 'AUTHENTICATION_FAILED': return tr("用户名或密码错误。");
    case 'AUTHENTICATION_THROTTLED':
    case 'CREDENTIAL_RATE_LIMITED': return tr("验证尝试过于频繁，请稍后重试。");
    case 'CREDENTIAL_SERVICE_BUSY': return tr("服务器繁忙，请稍后重试。");
    case 'REGISTRATION_DISABLED': return tr("服务器已关闭账号注册。");
    case 'DEVICE_LIMIT': return tr("该账号的设备数量已达上限。");
    case 'NOT_AUTHENTICATED':
    case 'DEVICE_KEY_REQUIRED': return tr("当前服务器或设备身份不支持账号功能。");
    case 'TIMEOUT': return tr("服务器无响应，可能尚不支持账号功能。");
    case 'SIGNAL_DISCONNECTED': return tr("未连接到信令服务器。");
    case 'ACCOUNT_SESSION_INVALID': return tr("登录已过期，请重新登录。");
    case 'DEVICE_NOT_FOUND': return tr("该设备已不在此账号下。");
    case 'PASSWORD_CHANGED': return tr("密码已修改。");
    case 'DEVICE_REMOVED': return tr("设备已从账号移除。");
    default: return tr("操作失败，请稍后重试。");
  }
}
export function encodeCredential(credential: AccountCredential): string {
  return JSON.stringify(credential);
}
// 读取安全存储中的凭据；格式不合法时视为未登录。
export function decodeCredential(text: string): AccountCredential | undefined {
  if (!text) return undefined;
  try {
    const value = JSON.parse(text) as AccountCredential;
    if (typeof value.username !== 'string' || typeof value.token !== 'string' ||
        !validUsername(value.username) || !validToken(value.token)) return undefined;
    return { username: value.username, token: value.token };
  } catch { return undefined; }
}

export class AccountState {
  static readonly JOIN_PREFIX: string = 'acct-v1:';
  static readonly REQUEST_TIMEOUT: number = 15000;
  static readonly REFRESH_INTERVAL: number = 60000;
  private loaded: boolean = false;
  private loggedIn: boolean = false;
  private busy: boolean = false;
  private username: string = '';
  private token: string = '';
  private error: string = '';
  private notice: string = '';
  private retryAfter: number = 0;
  private devices: AccountDevice[] = [];
  private pending: string = 'none';
  private requestId: string = '';
  private started: number = 0;
  private refreshId: string = '';
  private refreshing: boolean = false;
  private refreshManual: boolean = false;
  private refreshStarted: number = -1;
  private sequence: number = 0;
  private credentialChanged: boolean = false;
  private refreshNeeded: boolean = false;

  // 启动或切换服务器时恢复该服务器保存的令牌。令牌未经服务器确认前先按已登录显示，
  // 随后的设备列表请求若返回 ACCOUNT_SESSION_INVALID 会清除它。
  restore(credential: AccountCredential | undefined): void {
    const valid = credential !== undefined && validUsername(credential.username) && validToken(credential.token);
    this.loaded = this.busy = this.refreshing = this.refreshManual = false;
    this.devices = []; this.error = this.notice = ''; this.retryAfter = 0;
    this.pending = 'none'; this.requestId = this.refreshId = ''; this.refreshStarted = -1;
    this.credentialChanged = this.refreshNeeded = false;
    this.loggedIn = valid;
    this.username = valid && credential ? credential.username : '';
    this.token = valid && credential ? credential.token : '';
  }
  // 凭据变化后返回新的凭据（令牌为空表示应删除），调用方负责写入安全存储。
  takeCredentialChange(): AccountCredential | undefined {
    if (!this.credentialChanged) return undefined;
    this.credentialChanged = false;
    return { username: this.token ? this.username : '', token: this.token };
  }
  // 响应处理后是否需要重新拉取设备列表。
  takeRefresh(): boolean {
    const value = this.refreshNeeded; this.refreshNeeded = false; return value;
  }
  hasToken(): boolean { return this.token.length > 0; }
  isBusy(): boolean { return this.busy; }

  // 登录或注册：移动端不是被控设备，必须带 bind_device=false。已有请求进行中时返回 undefined。
  login(username: string, password: string, registration: boolean, deviceName: string, now: number): AccountRequest | undefined {
    if (this.busy) return undefined;
    this.begin(now, 'login');
    // 去掉代理项字符，避免截断后产生无法被原生 JSON 解析的孤立代理项。
    return { type: registration ? 'account_register' : 'account_login', request_id: this.requestId,
      username: username, password: password, bind_device: false, client: 'harmonyos',
      device_name: deviceName.replace(SURROGATES, '').substring(0, 64) };
  }
  // 退出登录：无论服务器是否响应都立即清除本地令牌；返回的请求用于通知服务器撤销该令牌。
  logout(): AccountRequest | undefined {
    const token = this.token;
    this.signedOut(); this.error = this.notice = ''; this.retryAfter = 0;
    this.loaded = false; this.busy = false; this.pending = 'none';
    if (!token) return undefined;
    return { type: 'account_logout', request_id: `account-${++this.sequence}`, account_token: token, unbind_device: false };
  }
  changePassword(current: string, next: string, now: number): AccountRequest | undefined {
    if (this.busy || !this.token) return undefined;
    this.begin(now, 'password');
    return { type: 'account_change_password', request_id: this.requestId, account_token: this.token,
      old_password: current, new_password: next };
  }
  removeDevice(deviceId: string, now: number): AccountRequest | undefined {
    if (this.busy || !this.token) return undefined;
    this.begin(now, 'remove');
    return { type: 'account_remove_device', request_id: this.requestId, account_token: this.token, device_id: deviceId };
  }
  // 设备列表请求；manual 表示用户主动刷新，此时失败和超时需要给出提示。
  refresh(now: number, manual: boolean): AccountRequest | undefined {
    if (!this.token) return undefined;
    this.refreshId = `list-${++this.sequence}`;
    this.refreshing = true; this.refreshManual = manual; this.refreshStarted = now;
    if (manual) { this.error = ''; this.retryAfter = 0; }
    return { type: 'account_devices', request_id: this.refreshId, account_token: this.token };
  }
  // 登录后、信令重连后及每 60 秒需要刷新一次。
  refreshDue(now: number): boolean {
    return this.token.length > 0 && (this.refreshStarted < 0 || now - this.refreshStarted >= AccountState.REFRESH_INTERVAL);
  }
  // 请求没有发出（信令未连接或原生层拒绝）。
  sendFailed(id: string): void {
    if (this.busy && id === this.requestId) {
      this.busy = false; this.pending = 'none'; this.error = 'SIGNAL_DISCONNECTED';
    } else if (this.refreshing && id === this.refreshId) {
      this.refreshing = false;
      if (this.refreshManual) this.error = 'SIGNAL_DISCONNECTED';
    }
  }
  // 仅用于界面本地校验失败时显示错误。
  reject(code: string): void { this.error = code; this.notice = ''; this.retryAfter = 0; }
  clearMessage(): void { this.error = this.notice = ''; this.retryAfter = 0; }

  // 返回 true 表示消息属于账号协议并已处理。
  receive(message: AccountResponse): boolean {
    if (typeof message.type !== 'string' || !message.type.startsWith('account_')) return false;
    const id = typeof message.request_id === 'string' ? message.request_id : '';
    const success = message.status === 'success';
    const code = typeof message.error_code === 'string' ? message.error_code : '';
    if (message.type === 'account_devices') {
      if (!this.refreshId || id !== this.refreshId) return true;
      const manual = this.refreshManual;
      this.refreshing = false;
      if (success) {
        if (message.logged_in !== true) { this.signedOut(); this.loaded = true; return true; }
        this.loaded = true; this.loggedIn = true;
        if (typeof message.username === 'string' && validUsername(message.username) && message.username !== this.username) {
          this.username = message.username; this.credentialChanged = true;
        }
        this.devices = AccountState.parseDevices(message.devices);
      } else if (code === 'ACCOUNT_SESSION_INVALID') {
        this.signedOut(); this.loaded = true; this.error = code;
      } else if (manual) {
        this.error = code ? code : 'SERVER_ERROR';
      }
      return true;
    }
    if (!this.busy || id !== this.requestId) return true;
    this.busy = false;
    const kind = this.pending; this.pending = 'none';
    if (success) {
      this.error = ''; this.retryAfter = 0;
      if (kind === 'login') {
        const token = typeof message.account_token === 'string' ? message.account_token : '';
        if (!validToken(token)) { this.error = 'SERVER_ERROR'; return true; }
        this.loggedIn = true; this.token = token; this.loaded = false; this.devices = [];
        if (typeof message.username === 'string' && validUsername(message.username)) this.username = message.username;
        this.credentialChanged = true;
      } else if (kind === 'password') this.notice = 'PASSWORD_CHANGED';
      else if (kind === 'remove') this.notice = 'DEVICE_REMOVED';
      this.refreshNeeded = true;
    } else {
      this.error = code ? code : 'SERVER_ERROR';
      this.retryAfter = typeof message.retry_after === 'number' && message.retry_after > 0 ? Math.floor(message.retry_after) : 0;
      if (code === 'ACCOUNT_SESSION_INVALID') this.signedOut();
      // 设备已不在账号下：本地列表过期，需要重新拉取。
      else if (kind === 'remove' && code === 'DEVICE_NOT_FOUND') this.refreshNeeded = true;
    }
    return true;
  }
  // 信令断开后下次连上需要重新拉取；列表保留，离线时仍可查看。
  disconnected(): void {
    this.refreshId = ''; this.refreshing = false; this.refreshStarted = -1;
    if (this.busy) { this.busy = false; this.pending = 'none'; this.error = 'SIGNAL_DISCONNECTED'; }
  }
  // 目标设备在当前账号下，可以使用账号令牌连接。
  authorizes(remoteId: string): boolean {
    return this.loggedIn && this.token.length > 0 &&
      this.devices.some((device: AccountDevice) => device.id === remoteId && !device.self);
  }
  // 账号授权连接使用的密码字段；未登录时为空。
  joinPassword(): string { return this.token ? AccountState.JOIN_PREFIX + this.token : ''; }
  // 超时检查并返回当前状态快照。旧服务器不认识账号消息，不会回复。
  snapshot(now: number): AccountSnapshot {
    if (this.busy && now - this.started > AccountState.REQUEST_TIMEOUT) {
      this.busy = false; this.pending = 'none'; this.error = 'TIMEOUT';
    }
    if (this.refreshing && now - this.refreshStarted > AccountState.REQUEST_TIMEOUT) {
      this.refreshing = false; this.refreshId = '';
      if (this.refreshManual) this.error = 'TIMEOUT';
    }
    return { loaded: this.loaded, loggedIn: this.loggedIn, busy: this.busy, refreshing: this.refreshing && this.refreshManual,
      username: this.username, error: this.error, notice: this.notice, retryAfter: this.retryAfter, devices: this.devices };
  }
  private begin(now: number, kind: string): void {
    this.busy = true; this.pending = kind; this.started = now;
    this.error = this.notice = ''; this.retryAfter = 0;
    this.requestId = `account-${++this.sequence}`;
  }
  private signedOut(): void {
    if (this.token || this.username) this.credentialChanged = true;
    this.loggedIn = false; this.token = ''; this.username = ''; this.devices = [];
    this.refreshId = ''; this.refreshing = false;
  }
  private static parseDevices(list: AccountDeviceInfo[] | undefined): AccountDevice[] {
    const devices: AccountDevice[] = [];
    if (!Array.isArray(list)) return devices;
    for (const item of list) {
      if (devices.length >= MAX_DEVICES) break;
      if (!item || typeof item.id !== 'string' || !item.id || item.id.length > 64) continue;
      const name = typeof item.name === 'string' ? item.name : '';
      devices.push({ id: item.id, name: name, platform: typeof item.platform === 'string' ? item.platform : '',
        online: item.online === true, self: item.self === true });
    }
    // 在线设备排在前面，其余保持服务器顺序。
    return devices.filter((d: AccountDevice) => d.online).concat(devices.filter((d: AccountDevice) => !d.online));
  }
}
