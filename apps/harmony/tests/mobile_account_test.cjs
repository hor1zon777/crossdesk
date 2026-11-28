const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require(process.argv[2]);
const root = process.argv[3];
const modules = {};
// 与其他移动端测试一致：直接转译生产 ArkTS 源码并在沙箱中运行。
function load(name) {
  if (modules[name]) return modules[name];
  const exports = {};
  modules[name] = exports;
  vm.runInNewContext(ts.transpileModule(fs.readFileSync(path.join(root, name + '.ets'), 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 }
  }).outputText, { exports, console, Map, Set, Number, Math, JSON, Date,
    require: required => { if (required.startsWith('./')) return load(required.slice(2)); throw Error(required); } });
  return exports;
}
const { AccountState, accountMessage, decodeCredential, encodeCredential, utf8Length, validateAccountForm, validatePasswordChange } = load('AccountState');
// 沙箱内对象的原型不同，先序列化再比较。
const plain = value => JSON.parse(JSON.stringify(value));
const same = (actual, expected, message) => assert.deepStrictEqual(plain(actual), plain(expected), message);
const token = 'ab'.repeat(32), other = 'cd'.repeat(32);
const credential = { username: 'alice', token };
const devices = [
  { id: '222222222', name: 'Laptop', platform: 'macos', online: false, self: false },
  { id: '111111111', name: 'Office-PC', platform: 'windows', online: true, self: false },
  { id: '333333333', name: 'Self', platform: 'windows', online: true, self: true },
  { name: 'missing id' }, null, { id: 5 }
];
function listed(account, now = 0, manual = false) {
  const request = account.refresh(now, manual);
  assert(account.receive({ type: 'account_devices', request_id: request.request_id, status: 'success', logged_in: true, username: 'alice', devices }));
  return request;
}

// 表单与凭据校验
assert.equal(validateAccountForm('ab', 'password1', '', false), 'INVALID_USERNAME');
assert.equal(validateAccountForm('a b c', 'password1', '', false), 'INVALID_USERNAME');
assert.equal(validateAccountForm('a'.repeat(33), 'password1', '', false), 'INVALID_USERNAME');
assert.equal(validateAccountForm('Alice.X@y-z_1', 'short', '', false), '', '登录不检查密码长度策略');
assert.equal(validateAccountForm('alice', '', '', false), 'AUTHENTICATION_FAILED');
assert.equal(validateAccountForm('alice', 'short', 'short', true), 'INVALID_PASSWORD');
assert.equal(validateAccountForm('alice', 'password1', 'password2', true), 'PASSWORD_MISMATCH');
assert.equal(validateAccountForm('alice', 'password1', 'password1', true), '');
assert.equal(validateAccountForm('alice', '密'.repeat(43), '密'.repeat(43), true), 'INVALID_PASSWORD', '密码按 UTF-8 字节计，最多 128');
assert.equal(utf8Length('a密😀'), 1 + 3 + 4);
assert.equal(validatePasswordChange('', 'password1', 'password1'), 'AUTHENTICATION_FAILED');
assert.equal(validatePasswordChange('old', 'short', 'short'), 'INVALID_PASSWORD');
assert.equal(validatePasswordChange('old', 'password1', 'password2'), 'PASSWORD_MISMATCH');
assert.equal(validatePasswordChange('old', 'password1', 'password1'), '');
same(decodeCredential(encodeCredential(credential)), credential);
for (const bad of ['', '{', '{"username":"alice","token":"short"}', '{"username":"a","token":"' + token + '"}', '{"username":1,"token":2}', 'null'])
  assert.equal(decodeCredential(bad), undefined, bad);
for (const [code, text] of [['INVALID_USERNAME', '用户名须为 3–32 位字母、数字或 _ . @ -。'], ['ACCOUNT_EXISTS', '该用户名已被注册。'],
    ['AUTHENTICATION_THROTTLED', '验证尝试过于频繁，请稍后重试。'], ['CREDENTIAL_RATE_LIMITED', '验证尝试过于频繁，请稍后重试。'],
    ['TIMEOUT', '服务器无响应，可能尚不支持账号功能。'], ['ACCOUNT_SESSION_INVALID', '登录已过期，请重新登录。'],
    ['SERVER_ERROR', '操作失败，请稍后重试。'], ['SOMETHING_NEW', '操作失败，请稍后重试。']])
  assert.equal(accountMessage(code), text, code);
assert.equal(accountMessage(''), '');

// 登录：移动端必须声明 bind_device=false 与 client=harmonyos，并拒绝并发请求
let account = new AccountState();
let login = account.login('alice', 'password1', false, 'Mate 70', 1000);
same({ ...login, request_id: undefined }, { type: 'account_login', request_id: undefined, username: 'alice', password: 'password1',
  bind_device: false, client: 'harmonyos', device_name: 'Mate 70' });
assert(login.request_id.length > 0 && login.request_id.length <= 64);
assert.equal(account.login('alice', 'password1', true, 'Mate 70', 1000), undefined);
assert(account.snapshot(1000).busy);
assert.equal(account.refresh(1000, false), undefined, '没有令牌时不请求设备列表');
assert.equal(account.login('alice', 'x', false, 'x'.repeat(100) + '😀', 0), undefined);
assert.equal(new AccountState().login('a', 'b', true, '设备\ud83d', 0).type, 'account_register');
assert.equal(new AccountState().login('a', 'b', false, 'x'.repeat(100), 0).device_name.length, 64);
assert(!/[\ud800-\udfff]/.test(new AccountState().login('a', 'b', false, '设备😀', 0).device_name));
// 其他请求号的响应不会结束请求
assert(account.receive({ type: 'account_login', request_id: 'other', status: 'success', account_token: token, username: 'alice' }));
assert(account.snapshot(1000).busy && !account.snapshot(1000).loggedIn);
assert.equal(account.receive({ type: 'recent_connections_presence' }), false);
// 失败
assert(account.receive({ type: 'account_login', request_id: login.request_id, status: 'failed', error_code: 'AUTHENTICATION_THROTTLED', retry_after: 30 }));
let snapshot = account.snapshot(1000);
assert(!snapshot.busy && !snapshot.loggedIn && snapshot.error === 'AUTHENTICATION_THROTTLED' && snapshot.retryAfter === 30);
assert.equal(account.takeCredentialChange(), undefined);
// 成功：令牌必须是 64 位十六进制，成功后请求刷新
login = account.login('alice', 'password1', false, 'Mate 70', 2000);
assert(account.receive({ type: 'account_login', request_id: login.request_id, status: 'success', username: 'alice', account_token: 'bad' }));
assert.equal(account.snapshot(2000).error, 'SERVER_ERROR');
assert(!account.snapshot(2000).loggedIn && !account.takeRefresh() && account.takeCredentialChange() === undefined);
login = account.login('alice', 'password1', false, 'Mate 70', 2000);
assert(account.receive({ type: 'account_login', request_id: login.request_id, status: 'success', username: 'Alice', account_token: token, device_bound: false }));
snapshot = account.snapshot(2000);
assert(snapshot.loggedIn && !snapshot.busy && snapshot.username === 'Alice' && !snapshot.loaded);
assert(account.takeRefresh() && !account.takeRefresh());
same(account.takeCredentialChange(), { username: 'Alice', token });
assert.equal(account.takeCredentialChange(), undefined);
assert.equal(account.joinPassword(), 'acct-v1:' + token);

// 设备列表：在线优先，丢弃非法项；自己不可作为连接目标
const refresh = listed(account, 3000);
same(account.takeCredentialChange(), { username: 'alice', token }, '服务器返回的规范用户名会更新保存的凭据');
same(refresh, { type: 'account_devices', request_id: refresh.request_id, account_token: token });
snapshot = account.snapshot(3000);
assert(snapshot.loaded && snapshot.loggedIn);
same(snapshot.devices.map(d => d.id), ['111111111', '333333333', '222222222']);
assert(account.authorizes('111111111') && account.authorizes('222222222'));
assert(!account.authorizes('333333333') && !account.authorizes('444444444'));
// 迟到或过期请求号的响应被忽略
const stale = account.refresh(4000, false);
const fresh = account.refresh(4001, false);
assert(account.receive({ type: 'account_devices', request_id: stale.request_id, status: 'success', logged_in: true, devices: [] }));
assert.equal(account.snapshot(4001).devices.length, 3);
assert(account.receive({ type: 'account_devices', request_id: fresh.request_id, status: 'success', logged_in: true, devices: [] }));
assert.equal(account.snapshot(4001).devices.length, 0);

// 60 秒刷新调度；断线后重连立即刷新
account.refresh(10000, false);
assert(!account.refreshDue(10000 + 59999) && account.refreshDue(10000 + 60000));
account.disconnected();
assert(account.refreshDue(10001), '信令重连后需要立即刷新');
assert(!new AccountState().refreshDue(0), '没有令牌不刷新');
// 自动刷新超时不打扰用户；手动刷新超时给出提示
account.refresh(20000, false);
assert.equal(account.snapshot(20000 + 15001).error, '');
assert(!account.snapshot(20000 + 15001).refreshing);
account.refresh(30000, true);
assert(account.snapshot(30001).refreshing);
assert.equal(account.snapshot(30000 + 15001).error, 'TIMEOUT');
account.refresh(40000, true);
account.sendFailed(account.refresh(40001, true).request_id);
assert.equal(account.snapshot(40002).error, 'SIGNAL_DISCONNECTED');

// 15 秒请求超时：旧服务器不回复
login = account.login('x', 'y', false, 'n', 50000);
assert(account.snapshot(50000 + 15000).busy);
snapshot = account.snapshot(50000 + 15001);
assert(!snapshot.busy && snapshot.error === 'TIMEOUT');
assert(account.receive({ type: 'account_login', request_id: login.request_id, status: 'success', account_token: other, username: 'late' }));
assert(account.snapshot(50000 + 15002).username === 'alice' && account.joinPassword() === 'acct-v1:' + token, '超时后的迟到响应不再生效');

// 修改密码、移除设备
let change = account.changePassword('old-password', 'new-password', 60000);
same({ ...change, request_id: undefined }, { type: 'account_change_password', request_id: undefined, account_token: token,
  old_password: 'old-password', new_password: 'new-password' });
assert.equal(account.removeDevice('111111111', 60000), undefined, '请求进行中不能再发起');
account.receive({ type: 'account_change_password', request_id: change.request_id, status: 'failed', error_code: 'AUTHENTICATION_FAILED' });
assert.equal(account.snapshot(60000).error, 'AUTHENTICATION_FAILED');
assert(account.snapshot(60000).loggedIn);
change = account.changePassword('old-password', 'new-password', 60001);
account.receive({ type: 'account_change_password', request_id: change.request_id, status: 'success' });
assert(account.snapshot(60001).notice === 'PASSWORD_CHANGED' && account.takeRefresh());
assert.equal(account.takeCredentialChange(), undefined, '修改密码后当前令牌继续有效');
const remove = account.removeDevice('111111111', 61000);
same({ ...remove, request_id: undefined }, { type: 'account_remove_device', request_id: undefined, account_token: token, device_id: '111111111' });
account.receive({ type: 'account_remove_device', request_id: remove.request_id, status: 'failed', error_code: 'DEVICE_NOT_FOUND' });
assert(account.snapshot(61000).error === 'DEVICE_NOT_FOUND' && account.takeRefresh(), '设备已不在账号下时需要重新拉取列表');
const removed = account.removeDevice('222222222', 62000);
account.receive({ type: 'account_remove_device', request_id: removed.request_id, status: 'success' });
assert(account.snapshot(62000).notice === 'DEVICE_REMOVED' && account.takeRefresh());
account.clearMessage();
assert(account.snapshot(62000).error === '' && account.snapshot(62000).notice === '');

// 令牌失效：撤销、过期、改密都会清除本地登录
const invalid = account.refresh(70000, false);
account.receive({ type: 'account_devices', request_id: invalid.request_id, status: 'failed', error_code: 'ACCOUNT_SESSION_INVALID' });
snapshot = account.snapshot(70000);
assert(!snapshot.loggedIn && snapshot.loaded && snapshot.error === 'ACCOUNT_SESSION_INVALID' && snapshot.devices.length === 0);
same(account.takeCredentialChange(), { username: '', token: '' });
assert.equal(account.joinPassword(), '');
assert(!account.authorizes('111111111'));
// 操作过程中令牌失效同样登出
account.restore(credential);
change = account.changePassword('a', 'b', 80000);
account.receive({ type: 'account_change_password', request_id: change.request_id, status: 'failed', error_code: 'ACCOUNT_SESSION_INVALID' });
assert(!account.snapshot(80000).loggedIn && account.takeCredentialChange().token === '');
// 服务器明确表示未登录
account.restore(credential);
const anonymous = account.refresh(90000, false);
account.receive({ type: 'account_devices', request_id: anonymous.request_id, status: 'success', logged_in: false });
assert(!account.snapshot(90000).loggedIn && account.takeCredentialChange().token === '');

// 恢复保存的令牌：先按已登录显示，等待服务器确认；非法凭据视为未登录
account.restore(credential);
snapshot = account.snapshot(100000);
assert(snapshot.loggedIn && !snapshot.loaded && snapshot.username === 'alice' && account.refreshDue(100000));
assert(!account.authorizes('111111111'), '设备列表确认前不放行');
account.restore({ username: 'alice', token: 'short' });
assert(!account.snapshot(0).loggedIn && !account.hasToken());
account.restore(undefined);
assert(!account.snapshot(0).loggedIn);

// 退出登录：立即清除本地令牌，并生成撤销请求；没有令牌时不发请求
account.restore(credential);
const logout = account.logout();
same({ ...logout, request_id: undefined }, { type: 'account_logout', request_id: undefined, account_token: token, unbind_device: false });
snapshot = account.snapshot(110000);
assert(!snapshot.loggedIn && !snapshot.busy && snapshot.username === '' && !account.hasToken());
same(account.takeCredentialChange(), { username: '', token: '' });
assert(account.receive({ type: 'account_logout', request_id: logout.request_id, status: 'success' }));
assert(!account.snapshot(110000).loggedIn);
assert.equal(account.logout(), undefined);
// 退出时即使有请求进行中也不会卡住
account.restore(credential);
account.changePassword('a', 'b', 120000);
assert(account.logout() && !account.snapshot(120000).busy);

// 信令断开：进行中的请求立即失败，列表保留
account.restore(credential); listed(account, 130000);
account.removeDevice('111111111', 130001);
account.disconnected();
snapshot = account.snapshot(130002);
assert(!snapshot.busy && snapshot.error === 'SIGNAL_DISCONNECTED' && snapshot.devices.length === 3);
// 本地校验失败
account.reject('PASSWORD_MISMATCH');
assert.equal(account.snapshot(0).error, 'PASSWORD_MISMATCH');
console.log('PASS: account validation, login/register requests, device list ordering, 15 s timeout and 60 s refresh, token invalidation, sign-out and credential round trip');
