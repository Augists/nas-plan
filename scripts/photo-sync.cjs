// Additive only. Keep automatic tags separate from user tags. Never
// populate existing shared albums, including albums with public links.
module.exports=async function sync({api,out,owner}){
 if((await api('users/me')).id!==owner) throw Error('Wrong Immich account')
 const albums=new Map(),tags=new Map()
 function add(map,name,id){
  if(!map.has(name)) map.set(name,new Set())
  map.get(name).add(id)
 }
 for(const [folder,labels,,,type,id] of out){
  if(type==='实况配套视频') continue
  const parts=folder.split('/')
  const values=labels.split(' ｜ ')
  for(const tag of values){
   if(!['抽样拟名','规则分组'].includes(tag)) add(tags,'Phone/'+tag,id)
  }
  if(parts[1].endsWith('行程')) add(albums,'Phone · '+parts[0]+'-'+parts[1],id)
  if(values.includes('抽样拟名')) add(albums,'Phone · '+parts[0]+'-'+parts.at(-1),id)
 }
 // Read actual membership on each pass so a partial run can resume.
 const query=`select coalesce(json_agg(r),'[]') from (
 select 'tags' as kind,t.id,t.value as name,array_remove(array_agg(x."assetId"),null) as ids,false as blocked
 from tag t left join tag_asset x on t.id=x."tagId"
 where t."userId"='${owner}' and t.value like 'Phone/%' group by t.id
 union all
 select 'albums',a.id,a."albumName",array_remove(array_agg(x."assetId"),null),
 (a.description is distinct from 'NAS 自动归档 v1'
 or exists(select 1 from album_user u where u."albumId"=a.id and u."userId"<>'${owner}')
 or exists(select 1 from shared_link l where l."albumId"=a.id))
 from album a left join album_asset x on a.id=x."albumId"
 where a."deletedAt" is null and a."albumName" like 'Phone · %'
 and exists(select 1 from album_user u where u."albumId"=a.id and u."userId"='${owner}' and u.role='owner')
 group by a.id) r`
 const current=JSON.parse(require('node:child_process').execFileSync('docker',
  ['exec','-e','PGOPTIONS=-c default_transaction_read_only=on','immich_postgres','psql','-XAt','-U','immich','-d','immich','-c',query],{maxBuffer:64e6}))
 let links=0,blocked=0
 for(const [kind,items] of [['tags',tags],['albums',albums]]){
  for(const [name,ids] of items){
   const matches=current.filter(r=>r.kind===kind&&r.name===name)
   if(matches.length>1||matches[0]?.blocked){blocked++;continue}
   let record=matches[0]
   if(!record){
    record=kind==='tags'?(await api('tags','PUT',{tags:[name]})).find(t=>t.value===name)
     :await api('albums','POST',{albumName:name,description:'NAS 自动归档 v1'})
   }
   if(!record?.id) throw Error('Missing Immich resource ID')
   for(const existing of record.ids||[]) ids.delete(existing)
   const missing=[...ids]
   for(let i=0;i<missing.length;i+=100){
    const batch=missing.slice(i,i+100)
    const result=await api(kind+'/'+record.id+'/assets','PUT',{ids:batch})
    if(result.length!==batch.length||result.some(r=>!r.success&&r.error!=='duplicate')) throw Error('Incomplete Immich update')
    links+=batch.length
   }
  }
 }
 console.log({links,blocked})
}
