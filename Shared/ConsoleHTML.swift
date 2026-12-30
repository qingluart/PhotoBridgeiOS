import Foundation

enum ConsoleHTML {
    static let html = #"""
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>PhotoBridge · 局域网相册 API 控制台</title>
<style>
:root{--bg:#f6f4f0;--card:#fff;--ink:#242835;--muted:#737988;--line:#e6e2da;--accent:#e07856;--accent2:#2d3142;--ok:#2e9b6f;--err:#d24b4b}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font:14px/1.55 -apple-system,BlinkMacSystemFont,"PingFang SC","Segoe UI",sans-serif}
header{background:var(--accent2);color:#fff;padding:20px 24px}
header h1{margin:0;font-size:20px;letter-spacing:.3px}
header p{margin:6px 0 0;opacity:.75;font-size:12px}
main{max-width:1080px;margin:0 auto;padding:20px}
.card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:16px 18px;margin-bottom:14px;box-shadow:0 2px 10px rgba(30,30,40,.03)}
.card h2{margin:0 0 12px;font-size:15px;display:flex;align-items:center;gap:8px}
.card h2 span{font-size:11px;font-weight:500;color:var(--muted)}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));gap:10px}
label{display:block;font-size:12px;color:var(--muted);margin-bottom:4px}
input,select,textarea{width:100%;padding:8px 10px;border:1px solid var(--line);border-radius:8px;background:#fcfbf9;color:var(--ink);font:13px ui-monospace,SFMono-Regular,Menlo,monospace;outline:none}
input:focus,select:focus,textarea:focus{border-color:var(--accent)}
textarea{resize:vertical;min-height:70px}
.row{display:flex;gap:8px;flex-wrap:wrap;align-items:flex-end;margin-top:10px}
button{border:0;border-radius:8px;padding:8px 14px;background:var(--accent);color:#fff;font-size:13px;font-weight:600;cursor:pointer}
button:hover{filter:brightness(.95)}
button.secondary{background:#ebe8e2;color:var(--ink)}
button.ghost{background:transparent;color:var(--accent);border:1px solid var(--accent)}
button:disabled{opacity:.45;cursor:not-allowed}
.badge{display:inline-block;padding:2px 8px;border-radius:99px;font-size:11px;background:#f0ece6;color:var(--muted)}
.badge.ok{background:#e6f5ee;color:var(--ok)}
.badge.err{background:#fdeaea;color:var(--err)}
table{width:100%;border-collapse:collapse;font-size:12px;margin-top:12px}
th,td{text-align:left;padding:8px 6px;border-bottom:1px solid var(--line);vertical-align:middle}
th{color:var(--muted);font-weight:600}
td.id{font-family:ui-monospace,Menlo,monospace;word-break:break-all;max-width:220px}
.thumb{width:44px;height:44px;object-fit:cover;border-radius:6px;background:#eee}
pre{background:#1e2230;color:#e8e6f0;border-radius:10px;padding:14px;overflow:auto;max-height:340px;font:12px/1.5 ui-monospace,Menlo,monospace;white-space:pre-wrap;word-break:break-all}
#preview{max-width:100%;max-height:360px;border-radius:10px;border:1px solid var(--line);display:none;margin-top:10px}
.hint{font-size:12px;color:var(--muted);margin-top:8px}
</style>
</head>
<body>
<header>
  <h1>PhotoBridge · 局域网相册 API 控制台</h1>
  <p>iOS 27 相册管理权限 → 照片读取 → 相簿创建 → 图片移动 → 局域网 HTTP API</p>
</header>
<main>
  <div class="card">
    <h2>连接配置 <span class="badge" id="connBadge">未检测</span></h2>
    <div class="grid">
      <div><label>服务地址 Base URL</label><input id="base" placeholder="http://192.168.1.20:8088"></div>
      <div><label>API Token（App 内可查看/关闭）</label><input id="token" placeholder="可选，鉴权开启时必填"></div>
    </div>
    <div class="row">
      <button onclick="saveCfg()">保存配置</button>
      <button class="secondary" onclick="call('GET','/health')">健康检查</button>
      <button class="secondary" onclick="call('GET','/api/v1/status')">权限与状态</button>
      <button class="secondary" onclick="call('GET','/api/v1/endpoints')">接口清单</button>
    </div>
  </div>

  <div class="card">
    <h2>1. 查询照片 <span>GET /api/v1/photos</span></h2>
    <div class="grid">
      <div><label>limit</label><input id="pLimit" value="30"></div>
      <div><label>offset</label><input id="pOffset" value="0"></div>
      <div><label>mediaType（image/video/audio）</label><input id="pType" placeholder="留空全部"></div>
      <div><label>albumId（相簿 ID）</label><input id="pAlbum" placeholder="留空全部照片"></div>
    </div>
    <div class="row"><button onclick="loadPhotos()">查询照片</button><button class="ghost" onclick="fillSelectedIds()">把勾选照片填入下方 ID 框</button></div>
    <table id="photoTable" style="display:none">
      <thead><tr><th>选</th><th>预览</th><th>文件名</th><th>ID</th><th>拍摄时间</th><th>尺寸</th><th>操作</th></tr></thead>
      <tbody id="photoBody"></tbody>
    </table>
  </div>

  <div class="card">
    <h2>2. 相簿管理 <span>GET/POST /api/v1/albums</span></h2>
    <div class="row" style="margin-top:0">
      <button onclick="call('GET','/api/v1/albums')">列出相簿</button>
      <input id="albumName" placeholder="新相簿名称，如：2026春季班作品" style="max-width:280px">
      <button onclick="createAlbum()">创建相簿</button>
    </div>
    <table id="albumTable" style="display:none">
      <thead><tr><th>名称</th><th>数量</th><th>ID</th><th>操作</th></tr></thead>
      <tbody id="albumBody"></tbody>
    </table>
  </div>

  <div class="card">
    <h2>3. 移动 / 添加照片到相簿 <span>POST /api/v1/albums/{id}/photos</span></h2>
    <div class="grid">
      <div><label>目标相簿 ID</label><input id="mTarget" placeholder="从上方相簿列表复制"></div>
      <div><label>模式（move / copy）</label><select id="mMode"><option value="move">move（加入目标 + 从来源相簿移除）</option><option value="copy">copy（仅加入目标）</option></select></div>
    </div>
    <div style="margin-top:10px"><label>assetIds（每行一个照片 ID，支持逗号分隔）</label><textarea id="mIds" placeholder="从照片列表勾选后自动填入，或手动粘贴"></textarea></div>
    <div style="margin-top:10px"><label>removeFromAlbumIds（move 模式下要移除的来源相簿 ID，每行一个）</label><textarea id="mSources" placeholder="选填，例如原相簿 ID"></textarea></div>
    <div class="row">
      <button onclick="movePhotos()">执行移动 / 添加</button>
      <button class="secondary" onclick="callRaw('DELETE','/api/v1/albums/'+encodeURIComponent(document.getElementById('mTarget').value)+'/photos',{assetIds:parseIds(document.getElementById('mIds').value)})">从目标相簿移除这些照片</button>
    </div>
    <p class="hint">说明：iOS 不允许把照片从「所有照片 / 相机胶卷」移除，因此 move = 加入目标相簿 + 从你指定的来源相簿移除，原图始终保留。</p>
  </div>

  <div class="card">
    <h2>4. 图片读取 <span>GET /api/v1/photos/{id}/image?size=</span></h2>
    <div class="grid">
      <div><label>照片 ID</label><input id="imgId" placeholder="照片 localIdentifier"></div>
      <div><label>尺寸</label><select id="imgSize"><option value="thumbnail">thumbnail (240px)</option><option value="medium" selected>medium (1024px)</option><option value="original">original（原图）</option><option value="w600">w600（指定宽度）</option></select></div>
    </div>
    <div class="row"><button onclick="previewImage()">显示图片</button><button class="secondary" onclick="document.getElementById('preview').style.display='none'">隐藏预览</button></div>
    <img id="preview" alt="图片预览">
  </div>

  <div class="card">
    <h2>5. 自定义请求 & 响应 <span id="statusLine" class="badge">等待请求</span></h2>
    <div class="grid">
      <div><label>方法</label><select id="rMethod"><option>GET</option><option>POST</option><option>DELETE</option></select></div>
      <div><label>路径</label><input id="rPath" value="/api/v1/status"></div>
    </div>
    <div style="margin-top:10px"><label>JSON Body（POST / DELETE）</label><textarea id="rBody" placeholder='{"name":"示例相簿"}'></textarea></div>
    <div class="row"><button onclick="sendCustom()">发送请求</button><button class="secondary" onclick="copyCurl()">复制 curl</button></div>
    <pre id="output">// 响应将显示在这里</pre>
  </div>
</main>
<script>
const $=id=>document.getElementById(id);
function cfg(){
  let base=localStorage.getItem('pb_base')||(location.protocol.startsWith('http')?location.origin:'');
  let token=localStorage.getItem('pb_token')||'';
  $('base').value=base; $('token').value=token;
}
function saveCfg(){localStorage.setItem('pb_base',$('base').value.trim().replace(/\/+$/,''));localStorage.setItem('pb_token',$('token').value.trim());}
function headers(){const h={};const t=$('token').value.trim();if(t){h['Authorization']='Bearer '+t;h['X-API-Token']=t;}return h;}
function parseIds(s){return s.split(/[\n,，\s]+/).map(x=>x.trim()).filter(Boolean);}
async function request(method,path,body){
  const base=$('base').value.trim().replace(/\/+$/,'');
  if(!base){alert('请先填写服务地址，例如 http://192.168.1.20:8088');return;}
  const opt={method,headers:headers()};
  if(body!==undefined){opt.headers['Content-Type']='application/json';opt.body=JSON.stringify(body);}
  const t0=Date.now();
  try{
    const res=await fetch(base+path,opt);
    const text=await res.text();
    let out=text;
    try{out=JSON.stringify(JSON.parse(text),null,2);}catch(e){}
    $('statusLine').textContent=res.status+' '+res.statusText+' · '+(Date.now()-t0)+'ms';
    $('statusLine').className='badge '+(res.ok?'ok':'err');
    $('connBadge').textContent=res.ok?'已连接':'HTTP '+res.status;
    $('connBadge').className='badge '+(res.ok?'ok':'err');
    $('output').textContent=out;
    return {ok:res.ok,data:(()=>{try{return JSON.parse(text);}catch(e){return text;}})()};
  }catch(e){
    $('statusLine').textContent='请求失败';$('statusLine').className='badge err';
    $('connBadge').textContent='无法连接';$('connBadge').className='badge err';
    $('output').textContent='错误：'+e.message+'\n\n请确认：\n1. iPhone 与本机在同一 Wi-Fi\n2. iOS App 前台运行且「局域网服务」已开启\n3. 已允许「本地网络」权限\n4. 防火墙未拦截端口';
  }
}
const call=(m,p)=>request(m,p);
function callRaw(m,p,body){$('rMethod').value=m;$('rPath').value=p;$('rBody').value=body?JSON.stringify(body,null,2):'';return request(m,p,body);}
async function loadPhotos(){
  const q=new URLSearchParams({limit:$('pLimit').value||'30',offset:$('pOffset').value||'0'});
  if($('pType').value.trim())q.set('mediaType',$('pType').value.trim());
  if($('pAlbum').value.trim())q.set('albumId',$('pAlbum').value.trim());
  const r=await request('GET','/api/v1/photos?'+q);
  if(!r||!r.ok||!r.data.items)return;
  $('photoTable').style.display='table';$('photoBody').innerHTML='';
  r.data.items.forEach(p=>{
    const tr=document.createElement('tr');
    tr.innerHTML='<td><input type="checkbox" class="pick" value="'+encodeURIComponent(p.id)+'"></td>'+
      '<td><img class="thumb" src="'+$('base').value.replace(/\/+$/,'')+p.thumbnailURL+'" loading="lazy"></td>'+
      '<td>'+esc(p.filename||'—')+'</td><td class="id">'+esc(p.id)+'</td>'+
      '<td>'+esc((p.creationDate||'').slice(0,19).replace('T',' '))+'</td>'+
      '<td>'+p.pixelWidth+'×'+p.pixelHeight+'</td>'+
      '<td><button class="ghost" onclick="$(\'imgId\').value=this.dataset.id;previewImage() " data-id="'+encodeURIComponent(p.id)+'">看图</button></td>';
    $('photoBody').appendChild(tr);
  });
}
function fillSelectedIds(){
  const ids=[...document.querySelectorAll('.pick:checked')].map(x=>decodeURIComponent(x.value));
  $('mIds').value=ids.join('\n');
  if(ids.length)$('imgId').value=ids[0];
}
async function loadAlbums(){
  const r=await request('GET','/api/v1/albums');
  if(!r||!r.ok||!r.data.items)return;
  $('albumTable').style.display='table';$('albumBody').innerHTML='';
  r.data.items.forEach(a=>{
    const tr=document.createElement('tr');
    tr.innerHTML='<td>'+esc(a.name)+'</td><td>'+a.assetCount+'</td><td class="id">'+esc(a.id)+'</td>'+
      '<td><button class="ghost" onclick="$(\'pAlbum\').value=this.dataset.id;loadPhotos()" data-id="'+encodeURIComponent(a.id)+'">查看照片</button> '+
      '<button class="secondary" onclick="delAlbum(this.dataset.id)" data-id="'+encodeURIComponent(a.id)+'">删除相簿</button></td>';
    $('albumBody').appendChild(tr);
  });
}
function createAlbum(){callRaw('POST','/api/v1/albums',{name:$('albumName').value.trim(),ifExists:true}).then(()=>loadAlbums());}
function delAlbum(id){if(!confirm('只删除相簿本身，不删除照片，确认？'))return;call('DELETE','/api/v1/albums/'+id).then(()=>loadAlbums());}
function movePhotos(){
  const body={assetIds:parseIds($('mIds').value),mode:$('mMode').value,removeFromAlbumIds:parseIds($('mSources').value)};
  return callRaw('POST','/api/v1/albums/'+encodeURIComponent($('mTarget').value.trim())+'/photos',body);
}
function previewImage(){
  const base=$('base').value.replace(/\/+$/,'');
  const id=encodeURIComponent($('imgId').value.trim());
  if(!id)return alert('请填写照片 ID');
  const u=base+'/api/v1/photos/'+id+'/image?size='+$('imgSize').value;
  $('preview').src=u+'&_t='+Date.now();$('preview').style.display='block';
}
function sendCustom(){
  const body=$('rBody').value.trim();
  return request($('rMethod').value,$('rPath').value,body?JSON.parse(body):undefined);
}
function copyCurl(){
  const base=$('base').value.trim().replace(/\/+$/,''),t=$('token').value.trim();
  let c='curl -X '+$('rMethod').value+' "'+base+$('rPath').value+'"';
  if(t)c+=' -H "Authorization: Bearer '+t+'"';
  const b=$('rBody').value.trim();if(b)c+=' -H "Content-Type: application/json" -d \''+b.replace(/'/g,"'\\''")+'\'';
  navigator.clipboard.writeText(c).then(()=>alert('curl 已复制'));
}
function esc(s){return String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}
cfg();call('GET','/health');
</script>
</body>
</html>

"""#
}
