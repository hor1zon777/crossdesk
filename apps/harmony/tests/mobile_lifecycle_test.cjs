const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const ts = require(process.argv[2]), root = process.argv[3];
const commands = [], events = [], timers = new Map(), intervals = new Map(); let timerId = 0, time = 100;
let preferences = new Map(), secrets = new Map(), records = new Map(), saves = [], platforms = [];
class Store {
  constructor(){this.directory='/private/mobile';}
  flag(k,f=false){return preferences.get(k)??f;} number(k,f){return preferences.get(k)??f;} text(k,f=''){return preferences.get(k)??f;}
  put(k,v){preferences.set(k,v);} static scope(s,p){return `${s.trim().toLowerCase().replace(/\.$/,'')}:${p}`;}
  async secret(k){return secrets.get(k)??'';} async saveSecret(k,v){if(v)secrets.set(k,v);else secrets.delete(k);} async removeSecret(k){secrets.delete(k);}
  async trustKey(){return 'fixture-device-key';}
  recent(s){return records.get(s)??[];} clearPreviews(){this.cleared=true;}
  async saveRecent(s,d,p,f,account){saves.push({scope:s,device:{...d},password:p,account:account===true});records.set(s,[d]);if(d.remember&&!account)secrets.set(`password:${s}:${d.id}`,p);}
  metadata(s,id,n,p){for(const d of this.recent(s))if(d.id===id){d.name=n;d.platform=p;}}
  async delete(s,id){records.set(s,this.recent(s).filter(d=>d.id!==id));secrets.delete(`password:${s}:${id}`);}
  async savePreview(){this.previewSaved=true;} discardRaw(){} discardOutgoing(){}
}
class Platform {
  constructor(c,end,release,feedback){this.context=c;this.end=end;this.release=release;platforms.push(this);this.choosing=false;}
  resume(){} async connected(){this.active=true;} async background(){this.release();}
  disconnect(){this.active=false;} dispose(){this.disconnect();} setMuted(){} cancelRequests(){} orientation(){} videoSize(){} async surface(){}
  async version(){this.versionCalls=(this.versionCalls??0)+1;return undefined;}
  async choose(){return undefined;} save(){} openLink(){}
}
const modules={};
function load(name){
  if(modules[name])return modules[name];const exports={}; modules[name]=exports;
  vm.runInNewContext(ts.transpileModule(fs.readFileSync(path.join(root,name+'.ets'),'utf8'),{
    compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2020,experimentalDecorators:true}
  }).outputText,{exports,console,Observed:c=>c,Date,Map,Set,Number,Math,JSON,Uint8Array,ArrayBuffer,
    setTimeout:fn=>{timers.set(++timerId,fn);return timerId;},clearTimeout:id=>timers.delete(id),
    setInterval:fn=>{intervals.set(++timerId,fn);return timerId;},clearInterval:id=>intervals.delete(id),
    require:name=>{
      if(name==='libcrossdesk.so')return {default:{mobileCommand:s=>commands.push(JSON.parse(s)),mobilePoll:()=>JSON.stringify(events.splice(0))}};
      if(name==='@kit.AbilityKit')return {bundleManager:{BundleFlag:{GET_BUNDLE_INFO_DEFAULT:0},getBundleInfoForSelfSync:()=>({versionName:'1.6.1'})}};
      if(name==='@kit.ArkUI')return {display:{getDefaultDisplaySync:()=>({width:1080,height:2400})},promptAction:{showToast(){}}};
      if(name==='@kit.ArkTS')return {util:{TextDecoder:{create:()=>({decodeWithStream:()=> 'Privacy policy'})},TextEncoder:class{encodeInto(s){return Buffer.from(s);}}}};
      if(name==='@kit.BasicServicesKit')return {systemDateTime:{TimeType:{STARTUP:0},getUptime:()=>time},pasteboard:{},deviceInfo:{marketName:'Mate 70',productModel:'Model'}};
      if(name==='./MobileStore')return {MobileStore:Store};
      if(name==='./MobilePlatform')return {MobilePlatform:Platform,MobileLifecycle:{}};
      if(name.startsWith('./'))return load(name.slice(2));throw Error(name);
    }});return exports;
}
const {MobileController}=load('MobileController');
const context={cacheDir:'/private/cache',filesDir:'/private',resourceManager:{getRawFileContentSync:()=>new Uint8Array([1])}};
const flush=async()=>{for(let i=0;i<8;i++)await Promise.resolve();};
function feed(c,event){events.push({session:c.session,...event});c.poll();}
(async()=>{
  const c=new MobileController(context);await flush();assert.equal(commands.length,0);assert.equal(platforms[0].versionCalls,undefined);
  assert.equal(c.state.modal,'consent');await c.consent();await flush();
  assert(commands.some(c=>c.op==='start'));const start=commands.find(c=>c.op==='start');assert.equal(start.identity,'');
  feed(c,{type:'identity',identity:'123456789@secret'});await flush();
  assert.equal(secrets.get('identity:api.crossdesk.cn:9099'),'123456789@secret');
  feed(c,{type:'identity',identity:'123456789'});await flush();
  assert.equal(secrets.get('identity:api.crossdesk.cn:9099'),'123456789@secret'); // Public reconnect report cannot erase the password.
  feed(c,{type:'signal',status:1,controller:false,generation:1,id:'123456789'});
  assert.equal(c.state.signal,1);assert(commands.some(c=>c.op==='signal'&&c.message.type==='announcements_list'));
  await c.requestConnection('987654321');assert.equal(c.state.modal,'password');c.state.remember=true;c.begin('correct');
  const connect=commands.filter(c=>c.op==='connect').at(-1);assert.equal(connect.password,'correct');assert.equal(c.state.password,'');
  feed(c,{type:'data',connection:connect.connection,message:{type:3,host_info:{host_name:'Early desktop',platform:'windows',app_version:'1.6.1',supports_video_settings:true,displays:[{name:'Early display'}]}}});
  assert.equal(c.state.displays.length,1);assert(!commands.some(c=>c.op==='videoSettings'));
  feed(c,{type:'connection',connection:connect.connection,status:1});await flush();assert(c.state.ready);assert.equal(saves.length,1);assert.equal(saves[0].password,'correct');
  assert(commands.some(c=>c.op==='videoSettings'));assert.equal(saves[0].device.name,'Early desktop');
  feed(c,{type:'connection',connection:connect.connection,status:1});await flush();assert.equal(saves.length,1);
  feed(c,{type:'data',connection:connect.connection,message:{type:3,host_info:{host_name:'Desktop',platform:'windows',app_version:'1.6.1',supports_video_settings:true,displays:[{name:'Display1'}]}}});
  assert(c.video.supported);assert(commands.some(c=>c.op==='videoSettings'));assert.equal(c.state.displays.length,1);
  c.updateVideo(1,60);const settings=commands.filter(c=>c.op==='videoSettings').at(-1);
  feed(c,{type:'data',connection:connect.connection,message:{type:12,video_settings:{quality:settings.quality,frame_rate:60,preference:settings.preference,request_id:settings.request,accepted:false}}});
  assert.equal(c.state.videoRate,30);assert(c.video.failed);
  c.background();await flush();assert(c.state.ready);assert(!commands.slice(-2).some(c=>c.op==='disconnect'));assert(commands.some(c=>c.op==='release'));
  c.resume();await flush();c.end('');await c.requestConnection('987654321');
  assert.equal(c.state.modal,'connecting'); // Encrypted remembered password, no prompt.
  const second=commands.filter(c=>c.op==='connect').at(-1);
  feed(c,{type:'connection',connection:connect.connection,status:1});assert(!c.state.ready); // Superseded session.
  feed(c,{type:'connection',connection:second.connection,status:6});assert.equal(c.state.modal,'password');assert.match(c.state.notice,/密码错误/);
  const previousSession=c.session;c.saveSettings('private.example','9443');await flush();
  assert.equal(c.scope(),'private.example:9443');assert.equal(c.state.recent.length,0);
  feed(c,{session:previousSession,type:'identity',identity:'000000000@stale'});assert.notEqual(c.state.identity,'000000000');
  c.setPreviews(true);assert(c.state.previews);c.revoke();await flush();assert(!c.state.consent);assert(c.store.cleared);
  const calls=platforms[0].versionCalls;c.resume();await c.checkLocal(true);assert.equal(platforms[0].versionCalls,calls);
  c.destroy();assert.equal(intervals.size,0);
  await accountFlow();
  console.log('PASS: consent-before-network, encrypted identity/password use, duplicate/stale callbacks, controller-only lifecycle, ACK rollback, background retention, server isolation and revocation, account tokens and token-based connections');
  async function accountFlow(){
  // 账号登录：令牌随服务器隔离保存，同账号设备以 acct-v1:<令牌> 连接且不进入最近连接。
  const token='ab'.repeat(32),next='cd'.repeat(32),key='account:api.crossdesk.cn:9099';
  preferences.set('server','api.crossdesk.cn');preferences.set('port','9099');preferences.set('consent',true);
  secrets.set(key,JSON.stringify({username:'alice',token}));secrets.set('identity:api.crossdesk.cn:9099','123456789@secret');
  commands.length=0;saves.length=0;
  const d=new MobileController(context);await flush();
  assert(d.state.accountLoggedIn&&d.state.accountUsername==='alice'&&!d.state.accountLoaded);
  const mark=()=>commands.length;
  const sent=(type,from=0)=>commands.slice(from).filter(c=>c.op==='signal'&&c.message.type===type);
  feed(d,{type:'identity',identity:'123456789@secret'});
  feed(d,{type:'signal',status:1,controller:false,generation:1,id:'123456789'});
  const listRequests=sent('account_devices');assert.equal(listRequests.length,1,'信令连上后立即刷新设备列表一次');
  assert.equal(listRequests[0].message.account_token,token);
  const reply=(request,body)=>feed(d,{type:'signalMessage',generation:1,message:{type:request.type,request_id:request.request_id,...body}});
  reply(listRequests[0].message,{status:'success',logged_in:true,username:'alice',devices:[
    {id:'111111111',name:'Office-PC',platform:'windows',online:true,self:false},{id:'222222222',name:'Laptop',platform:'macos',online:false,self:false}]});
  assert(d.state.accountLoaded&&d.state.accountDevices.length===2&&d.state.accountDevices[0].id==='111111111');
  // 每 60 秒刷新：59 秒内不重复，之后发送新的请求
  const tick=()=>{for(let i=0;i<20;i++)d.poll();};
  let before=mark();time+=30000;tick();assert.equal(sent('account_devices',before).length,0);
  time+=31000;tick();assert.equal(sent('account_devices',before).length,1);
  // 在线设备使用令牌连接，且令牌不写入最近连接（离线设备由界面禁用按钮）
  before=mark();d.connectAccountDevice('999999999');assert(!commands.slice(before).some(c=>c.op==='connect'),'不在账号下的设备不放行');assert.equal(d.state.modal,'');
  d.connectAccountDevice('111111111');assert.equal(d.state.modal,'connecting');
  let connect=commands.filter(c=>c.op==='connect').at(-1);
  assert.equal(connect.remote,'111111111');assert.equal(connect.password,'acct-v1:'+token);assert.equal(connect.saved,false);
  feed(d,{type:'connection',connection:connect.connection,status:1});await flush();assert(d.state.ready);
  assert.equal(saves.length,1);assert.equal(saves[0].account,true);assert.equal(saves[0].password,'');
  assert(!JSON.stringify([...secrets]).includes('password:api.crossdesk.cn:9099:111111111')&&!JSON.stringify(saves).includes(token));
  d.end('');
  // 服务器拒绝账号授权：按旧流程弹出密码框，手动输入的密码不再替换成令牌
  d.connectAccountDevice('111111111');connect=commands.filter(c=>c.op==='connect').at(-1);assert.equal(connect.password,'acct-v1:'+token);
  feed(d,{type:'connection',connection:connect.connection,status:6});
  assert.equal(d.state.modal,'password');assert.equal(d.state.notice,'');assert.equal(d.state.remote,'111111111');
  d.begin('abc123');connect=commands.filter(c=>c.op==='connect').at(-1);assert.equal(connect.password,'abc123');
  d.end('');
  // 登录失效：清除本地令牌并提示重新登录
  reply(sent('account_devices').at(-1).message,{status:'failed',error_code:'ACCOUNT_SESSION_INVALID'});await flush();
  assert(!d.state.accountLoggedIn&&d.state.accountError==='登录已过期，请重新登录。'&&d.state.accountDevices.length===0);
  assert(!secrets.has(key));
  d.connectAccountDevice('111111111');assert(!d.state.connecting,'未登录时没有账号授权');
  // 登录：移动端不绑定设备，成功后保存令牌并刷新设备列表
  assert.equal(d.accountSubmit('ab','password1','',false),false);assert.equal(d.state.accountError,'用户名须为 3–32 位字母、数字或 _ . @ -。');
  before=mark();assert.equal(d.accountSubmit(' Alice ','password1','',false),true);assert(d.state.accountBusy);
  const request=sent('account_login',before)[0].message;
  assert.deepEqual({...request,request_id:0},{type:'account_login',request_id:0,username:'Alice',password:'password1',bind_device:false,client:'harmonyos',device_name:'Mate 70'});
  reply(request,{status:'success',username:'alice',account_token:next,token_expires_at:1790000000,device_bound:false});await flush();await flush();
  assert(d.state.accountLoggedIn&&!d.state.accountBusy);assert.equal(JSON.parse(secrets.get(key)).token,next);
  assert.equal(sent('account_devices',before).at(-1).message.account_token,next);
  // 服务器隔离：切换服务器后不使用旧令牌，切回后恢复
  d.saveSettings('other.example','9443');await flush();assert(!d.state.accountLoggedIn);
  d.saveSettings('api.crossdesk.cn','9099');await flush();assert(d.state.accountLoggedIn&&d.state.accountUsername==='alice');
  // 信令断开：请求立即失败；重连后再恢复
  feed(d,{type:'signal',status:3,controller:false,generation:5,id:'123456789'});
  assert.equal(d.accountSubmit('alice','x','',false),false);
  assert.equal(d.state.accountError,'未连接到信令服务器。');
  // 修改密码：成功后关闭面板；退出登录无论服务器是否响应都清除令牌
  feed(d,{type:'signal',status:1,controller:false,generation:6,id:'123456789'});
  const reply6=(r,b)=>feed(d,{type:'signalMessage',generation:6,message:{type:r.type,request_id:r.request_id,...b}});
  before=mark();d.state.modal='accountPassword';
  assert.equal(d.accountChangePassword('old-password','new-password','new-password'),true);
  const change=sent('account_change_password',before)[0].message;assert.equal(change.account_token,next);
  reply6(change,{status:'success'});assert.equal(d.state.modal,'');assert.equal(d.state.accountNotice,'密码已修改。');
  before=mark();d.accountRemove('111111111');const remove=sent('account_remove_device',before)[0].message;
  assert.equal(remove.device_id,'111111111');reply6(remove,{status:'success'});
  assert.equal(d.state.accountNotice,'设备已从账号移除。');assert(sent('account_devices',before).length>=1,'移除后重新拉取列表');
  before=mark();d.accountLogout();
  assert.equal(sent('account_logout',before)[0].message.account_token,next);
  assert(!d.state.accountLoggedIn);await flush();assert(!secrets.has(key));
  // 超时：旧服务器不回复时 15 秒后提示
  before=mark();assert.equal(d.accountSubmit('alice','password1','',false),true);
  time+=16000;tick();assert(!d.state.accountBusy);assert.equal(d.state.accountError,'服务器无响应，可能尚不支持账号功能。');
  d.destroy();assert.equal(intervals.size,0);
  }
})().catch(e=>{console.error(e);process.exitCode=1;});
