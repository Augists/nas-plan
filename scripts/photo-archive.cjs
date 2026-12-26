// Run with --apply to maintain the NAS view. SQL is read-only. Optional API updates can trigger XMP writes.
const path=require('node:path')
const owner=process.env.IMMICH_ARCHIVE_OWNER
if(!/^[a-f0-9-]{36}$/.test(owner||'')) throw Error('Set IMMICH_ARCHIVE_OWNER')
const apply=process.argv.includes('--apply')
const disk=process.env.NAS_DATA_ROOT||'/mnt/disk1', root=disk+'/Phone'
const state=process.env.HOME+'/.local/state/nas-photo-archive'
process.umask(0o077)
const fs=require('node:fs')
const sql=`select json_agg(t order by t.dt,t.id) from (
select a.id,a."originalPath" as source,a."fileCreatedAt" as captured,a."localDateTime" as dt,a."originalFileName" as name,a.type,
a."livePhotoVideoId" as live,a.width as w,a.height as h,e.model,e.city,e.state,
e.latitude as lat,e.longitude as lon
from asset a left join asset_exif e on a.id=e."assetId"
where not a."isExternal" and a."deletedAt" is null and a."ownerId"='${owner}'
and (a.visibility='timeline' or (a.visibility='hidden' and exists
(select 1 from asset p where p."livePhotoVideoId"=a.id and p."ownerId"=a."ownerId"
and p.visibility='timeline' and p."deletedAt" is null and not p."isExternal")))) t`
const rows=JSON.parse(require('node:child_process').execFileSync('docker',
['exec','-e','PGOPTIONS=-c default_transaction_read_only=on -c timezone=UTC','immich_postgres','psql','-XAt','-U','immich','-d','immich','-c',sql],{maxBuffer:32e6}))
if(!rows.length) throw Error('Empty archive snapshot')
const pairs=new Map(rows.filter(a=>a.live).map(a=>[a.live,a]))
const configDir=process.env.NAS_CONFIG_DIR || path.join(process.env.HOME,'.config/cachyos/nas-plan')
const rulesFile=path.join(configDir,'photo-rules.json')
const rules=fs.existsSync(rulesFile)?JSON.parse(fs.readFileSync(rulesFile,'utf8')):{}
const tr=rules.locations??{}
const sample=rules.events??{}
const homeRegions=new Set(rules.homeRegions??[])
const groups=[],latest=new Map()
for(const a of rows){
 if(pairs.has(a.id)) continue
 const day=a.dt.slice(0,10),stamp=Date.parse(a.dt)
 const conflict=a.state==='Heilongjiang' && a.lon<110 && a.lon!=null
 const screen=!a.model && /\.png$/i.test(a.name) && [1179,1125,1170,1242,1284,1290,828,750].includes(Math.min(a.w,a.h)) && Math.max(a.w,a.h)/Math.min(a.w,a.h)>1.75
 const place=conflict?'省名冲突':a.city?(tr[a.city]||a.city):a.lat!=null?'有坐标未定城市':'未定位'
 const region=conflict?'':tr[a.state]||a.state||''
 const loc=[region,place].filter(Boolean).join('·')
 const key=day+' '+(screen?'截图':loc)
 let g=latest.get(key)
 const far=g && a.lat!=null && Math.hypot((a.lat-g.lat)*111,(a.lon-g.lon)*85)>15
 if(!g||stamp-g.end>10800000||far){
  g={day,loc,screen,place,conflict,start:a.dt.slice(11,16),lat:a.lat,lon:a.lon,items:[]}
  latest.set(key,g);groups.push(g)
 }
 g.end=stamp;g.items.push(a);a.g=g
}
// Group consecutive days away from the configured home regions.
const trips=new Map(), regions=new Map()
for(const g of groups){
 const region=g.items[0].state
 if(!region||g.screen||g.conflict||homeRegions.has(region)) continue
 if(!regions.has(region)) regions.set(region,new Set())
 regions.get(region).add(g.day)
}
for(const [region,days] of regions){
 let streak=[]
 for(const d of [...days,null]){
  if(streak.length && (!d||Date.parse(d)-Date.parse(streak.at(-1))>86400000||d.slice(0,4)!==streak[0].slice(0,4))){
   if(streak.length>=2) for(const day of streak)
    trips.set(day+' '+region,streak[0].slice(5)+' '+(tr[region]||region)+'行程')
   streak=[]
  }
  streak.push(d)
 }
}
const counts=new Map()
for(const g of groups){
 const key=g.day+' '+g.place
 counts.set(key,Math.max(counts.get(key)||0,g.items.length))
}
for(const g of groups){
 const key=g.day+' '+g.place,n=g.items.length
 const title=!g.screen&&n===counts.get(key)&&sample[key]
 if(title && (typeof title!=='string'||/[\\/\x00-\x1f]/.test(title))) throw Error('Invalid event title')
 const event=n>=3&&!g.screen
 const travel=!g.screen && !g.conflict && g.items[0].state && trips.get(g.day+' '+g.items[0].state)
 const base=g.day.slice(0,4)+'/'+(travel||'日常/'+g.day.slice(5,7)+'月')+'/'
 const label=g.screen?'疑似截图':title|| (event?'连续拍摄':'零散记录')
 g.path=base+(g.screen?'截图与资料':event||title?g.day.slice(5)+' '+g.start.replace(':','')+' '+g.loc+' '+label:g.place==='未定位'||g.conflict?'待确认':'日常随拍/'+g.loc)
 g.tags=[travel?'旅行/'+travel:'',g.screen?'内容/疑似截图':'地点/'+g.loc.replace('·','/'),'事件/'+label,title?'抽样拟名':'规则分组',g.conflict||g.place==='未定位'||g.place.startsWith('有坐标')?'地点待核实':''].filter(Boolean).join(' ｜ ')
}
const out=rows.map(a=>{
 const parent=pairs.get(a.id),g=(parent||a).g
 return [g.path,g.tags,a.dt.slice(0,19).replace('T',' '),a.name,parent?'实况配套视频':a.live?'实况主图':a.type==='VIDEO'?'视频':'图片',a.id,parent?.id||a.live||'']
})
if(new Set(rows.map(a=>a.id)).size!==out.length||out.filter(r=>r[4]==='实况配套视频').length!==pairs.size)throw Error('配对或数量异常')
const head=['文件夹','分类标签','库内当地时间','原文件名','类型','Immich ID','配对 ID']
const quote=x=>'"'+String(x).replace(/^[=+@-]/,"'$&").replaceAll('"','""')+'"'
const csv='\ufeff'+[head,...out].map(r=>r.map(quote).join(',')).join('\r\n')
const dirs=new Map()
for(const r of out){if(!dirs.has(r[0]))dirs.set(r[0],[]);dirs.get(r[0]).push(r)}
const esc=x=>String(x).replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;')
const href=new Map()
function render(){
const html=[...dirs].sort(([a],[b])=>b.localeCompare(a)).map(([path,items])=>{
 const tags=[...new Set(items.map(r=>r[1]))].join(' · ')
 return '<details><summary>'+esc(path)+'　<b>'+items.length+' 个文件</b><small>'+esc(tags)+'</small></summary>'+items.map(r=>'<p>'+esc(r[2]+'　'+r[4]+'　')+'<a href="'+href.get(r[5])+'">'+esc(r[3])+'</a></p>').join('')+'</details>'
}).join('')
const page=`<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><title>Phone</title>
<style>body{font:16px/1.65 system-ui;max-width:960px;margin:auto;padding:4%;background:#f5f5ef;color:#163833}input,details{box-sizing:border-box;background:white;border:1px solid #dde3df;border-radius:10px;padding:14px;width:100%;margin:5px 0}summary{cursor:pointer;font-weight:650}small,p{display:block;font-weight:400;color:#526761;overflow-wrap:anywhere}b{color:#947240}header{position:sticky;top:0;background:#f5f5ef;padding:8px 0}</style>
<h1>Phone · ${new Date().toLocaleDateString("sv-SE")}</h1>${rows.length} 个文件 · ${rows.length-pairs.size} 个独立项目 · ${pairs.size} 组实况照片
<p>目录为原图链接，非独立备份。行程根据连续多日省份推测。按库内当地时间分组，日期和地点相同、间隔不超过 3 小时、距首个坐标约 15 公里以内的连续拍摄归为一组。无定位单列，截图按尺寸和格式推测。抽样拟名仅供参考。文件数包含配套视频。</p>
<header><input placeholder="搜索日期、地点、标签或文件名"><span></span></header>${html}
<script>const input=document.querySelector('input');input.oninput=()=>{let n=0;for(const d of document.querySelectorAll('details')){d.hidden=!input.value.trim().toLowerCase().split(/\\s+/).every(x=>d.textContent.toLowerCase().includes(x));if(!d.hidden)n++}document.querySelector('span').textContent=n+' 个文件夹'};input.oninput()</script>`

return page
}
// Only reconcile generated symlinks. Never unlink a regular file or follow an
// untrusted directory symlink when updating the view.
function directory(dir){
 if(dir!==root) directory(path.dirname(dir))
 const st=fs.lstatSync(dir,{throwIfNoEntry:false})
 if(!st) fs.mkdirSync(dir)
 else if(!st.isDirectory()) throw Error('Unsafe directory '+dir)
}
function target(rel){
 const full=path.resolve(root,rel)
 if(!full.startsWith(root+'/')||rel.split('/').some(s=>!s||s==='.'||s==='..')) throw Error('Invalid relative path')
 return full
}
function atomic(file,data){
 const temp=file+'.'+require('node:crypto').randomUUID()
 fs.writeFileSync(temp,data,{flag:'wx'})
 fs.renameSync(temp,file)
}
const wanted=new Map()
for(const [i,a] of rows.entries()){
 if(!['upload','library'].some(d=>a.source.startsWith('/data/'+d+'/'))||a.source.includes('..')) throw Error('Unexpected source')
 const src=disk+'/apps/immich'+a.source.slice(5)
 if(fs.realpathSync(src)!==src||!fs.statSync(src).isFile()) throw Error('Missing original')
 const safe=Array.from(a.name.replace(/[\x00-\x1f<>:"/\\|?*]/g,'_')).slice(-48).join('').replace(/[. ]+$/,'')
 const rel=out[i][0]+'/'+a.dt.slice(0,19).replaceAll(':','').replace('T','_')+'_'+a.id.slice(0,12)+'_'+safe
 const full=target(rel)
 href.set(a.id,rel.split('/').map(encodeURIComponent).join('/'))
 wanted.set(rel,path.relative(path.dirname(full),src))
}
if(wanted.size!==rows.length) throw Error('File name collision')
console.log({files:rows.length,pairs:pairs.size,folders:dirs.size,trips:new Set(trips.values()).size})
if(!apply) process.exit(0)
if(!fs.existsSync(disk+'/.nas-media-mounted')) throw Error('Data disk not mounted')
fs.mkdirSync(state,{recursive:true})
const manifest=state+'/links.json'
if(!fs.existsSync(manifest)&&fs.existsSync(root)) throw Error('Existing unmanaged directory')
const old=new Map(fs.existsSync(manifest)?JSON.parse(fs.readFileSync(manifest)):[])
if(!fs.existsSync(manifest)) atomic(manifest,'[]')
directory(root)
let added=0,removed=0
for(const [rel,link] of wanted){
 const full=target(rel)
 directory(path.dirname(full))
 const st=fs.lstatSync(full,{throwIfNoEntry:false})
 if(st){
  if(!st.isSymbolicLink()) throw Error('Conflict '+rel)
  if(fs.readlinkSync(full)===link) continue
  if(fs.readlinkSync(full)!==old.get(rel)) throw Error('Modified link')
  fs.unlinkSync(full)
 }
 fs.symlinkSync(link,full)
 added++
}
for(const [rel,link] of old){
 if(wanted.has(rel)) continue
 const full=target(rel)
 let dir=path.dirname(full)
 if(!fs.existsSync(dir)||fs.realpathSync(dir)!==dir) continue
 if(fs.lstatSync(full,{throwIfNoEntry:false})?.isSymbolicLink()&&fs.readlinkSync(full)===link){
  fs.unlinkSync(full)
  removed++
  while(dir!==root && !fs.readdirSync(dir).length){fs.rmdirSync(dir);dir=path.dirname(dir)}
 }
}
atomic(root+'/index.html',render())
atomic(root+'/items.csv',csv)
atomic(manifest,JSON.stringify([...wanted]))
console.log({added,removed})
const keyFile=path.join(configDir,'immich-api-key')
if(fs.existsSync(keyFile)){
 const st=fs.lstatSync(keyFile)
 if(!st.isFile()||st.uid!==process.getuid()||(st.mode&0o077)) throw Error('Unsafe key file')
 const key=fs.readFileSync(keyFile,'utf8').trim()
 if(!key) throw Error('Empty API key')
 const api=async (route,method='GET',body)=>{
  const res=await fetch('http://127.0.0.1:2283/api/'+route,{
   method,redirect:'error',signal:AbortSignal.timeout(60000),
   headers:{'x-api-key':key,'content-type':'application/json'},body:JSON.stringify(body)
  })
  if(!res.ok) throw Error(method+' '+route.split('/')[0]+' HTTP '+res.status)
  return res.json()
 }
 require('./photo-sync.cjs')({api,out,owner}).catch(e=>{console.error(e.message);process.exitCode=1})
} else console.log('Immich API disabled: missing key')
