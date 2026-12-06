import { useEffect, useState } from 'react';
import type { SupabaseClient } from '@supabase/supabase-js';
import { BookOpen, Pencil, Plus, Trash2, Video } from 'lucide-react';

type AccentNetwork = 'general' | 'mtn' | 'tigo' | 'telecel';
type Item = {
 id:string;
 kind:'article'|'video';
 title:string;
 message:string;
 video_url:string|null;
 priority:number;
 is_active:boolean;
 accent_network:AccentNetwork;
 created_at:string;
};
const blank = {
 kind:'article' as 'article'|'video',title:'',message:'',video_url:'',priority:'0',is_active:true,
 accent_network:'general' as AccentNetwork,
};

export default function AdminHelpLibrary({client,notify}:{client:SupabaseClient;notify:(message:string)=>void}){
 const [items,setItems]=useState<Item[]>([]),[draft,setDraft]=useState(blank),[editing,setEditing]=useState<string|null>(null),[file,setFile]=useState<File|null>(null),[saving,setSaving]=useState(false);
 async function load(){const {data,error}=await client.from('public_help_items').select('*').order('priority',{ascending:false}).order('created_at',{ascending:false});if(error){notify('Could not load help content. Apply migration 202610300001_help_videos_and_video_ads.sql first.');setItems([])}else setItems((data??[]) as Item[])}
 useEffect(()=>{void load()},[client]);
 function reset(){setDraft(blank);setEditing(null);setFile(null)}
 function edit(item:Item){setEditing(item.id);setDraft({kind:item.kind,title:item.title,message:item.message,video_url:item.video_url??'',priority:String(item.priority),is_active:item.is_active,accent_network:item.accent_network??'general'});setFile(null)}
 async function save(event:React.FormEvent){
  event.preventDefault();
  if(!draft.title.trim()||!draft.message.trim()){notify('Add a title and the tutorial text or video description.');return}
  if(draft.kind==='video'&&!file&&!draft.video_url.trim()){notify('Choose a video file or provide a video URL.');return}
  if(file&&(!['video/mp4','video/webm','video/quicktime'].includes(file.type)||file.size>50*1024*1024)){notify('Choose an MP4, WebM, or MOV video up to 50 MB.');return}
  setSaving(true);
  let videoUrl=draft.kind==='video'?draft.video_url.trim():'';
  if(file){const path=`${crypto.randomUUID()}-${file.name.replace(/[^a-zA-Z0-9._-]/g,'_')}`;const {error}=await client.storage.from('public-help-videos').upload(path,file,{upsert:false,contentType:file.type});if(error){notify(`Video upload failed: ${error.message}`);setSaving(false);return}videoUrl=client.storage.from('public-help-videos').getPublicUrl(path).data.publicUrl}
  const user=(await client.auth.getUser()).data.user;
  const payload={kind:draft.kind,title:draft.title.trim(),message:draft.message.trim(),video_url:draft.kind==='video'?videoUrl:null,priority:Math.max(0,Math.min(1000,Number(draft.priority)||0)),is_active:draft.is_active,accent_network:draft.accent_network,...(editing?{}:{created_by:user?.id})};
  const result=editing?await client.from('public_help_items').update(payload).eq('id',editing):await client.from('public_help_items').insert(payload);
  setSaving(false);
  if(result.error){notify(`Could not save help item: ${result.error.message}`);return}
  notify(editing?'Help item updated.':'Help item published.');reset();await load();
 }
 async function remove(item:Item){if(!window.confirm(`Delete “${item.title}”?`))return;const {error}=await client.from('public_help_items').delete().eq('id',item.id);if(error)notify(`Could not delete item: ${error.message}`);else{notify('Help item deleted.');if(editing===item.id)reset();await load()}}
 return <div className="admin-public-updates">
  <section className="admin-card admin-update-form-card">
   <div className="admin-card-heading"><div><h2>{editing?'Edit folder item':'Add Short Code & Info item'}</h2><p>Add a written guide or upload a video tutorial. Published items appear in the customer and agent folders.</p></div></div>
   <div className="admin-announcement-tabs"><button type="button" className={draft.kind==='article'?'active':''} onClick={()=>setDraft(d=>({...d,kind:'article',video_url:''}))}><BookOpen size={15}/> Written guide</button><button type="button" className={draft.kind==='video'?'active':''} onClick={()=>setDraft(d=>({...d,kind:'video'}))}><Video size={15}/> Video tutorial</button></div>
   <form className="admin-update-form" onSubmit={event=>void save(event)}>
    <label>Title<input maxLength={120} required value={draft.title} onChange={e=>setDraft(d=>({...d,title:e.target.value}))} placeholder="e.g. How to place a bulk order"/></label>
    <label>{draft.kind==='video'?'Video description':'Information / short code details'}<textarea maxLength={4000} rows={5} required value={draft.message} onChange={e=>setDraft(d=>({...d,message:e.target.value}))} placeholder={draft.kind==='video'?'Explain what this tutorial shows…':'Write the instructions or short code details…'}/></label>
    <label>Card edge color<select value={draft.accent_network} onChange={e=>setDraft(d=>({...d,accent_network:e.target.value as AccentNetwork}))}><option value="general">General · purple</option><option value="mtn">MTN · yellow</option><option value="tigo">Tigo · blue</option><option value="telecel">Telecel · red</option></select><small>Use the network color that matches this guide. General keeps the standard purple edge.</small></label>
    {draft.kind==='video'&&<><label>Upload video<input type="file" accept="video/mp4,video/webm,video/quicktime" onChange={e=>setFile(e.target.files?.[0]??null)}/><small>MP4, WebM, or MOV · maximum 50 MB</small></label><label>Or video URL<input type="url" value={draft.video_url} onChange={e=>setDraft(d=>({...d,video_url:e.target.value}))} placeholder="https://…"/></label></>}
    <div className="admin-update-grid"><label>Priority<input type="number" min="0" max="1000" value={draft.priority} onChange={e=>setDraft(d=>({...d,priority:e.target.value}))}/></label><label>Status<select value={draft.is_active?'true':'false'} onChange={e=>setDraft(d=>({...d,is_active:e.target.value==='true'}))}><option value="true">Published</option><option value="false">Hidden</option></select></label></div>
    <div className="admin-update-form-actions"><button className="primary" type="submit" disabled={saving}>{saving?'Saving…':editing?'Save Changes':draft.kind==='video'?'Publish Tutorial':'Publish Guide'} {editing?<Pencil size={16}/>:<Plus size={17}/>}</button>{editing&&<button type="button" className="admin-update-cancel" onClick={reset}>Cancel</button>}</div>
   </form>
  </section>
  <section className="admin-card admin-published-updates"><div className="admin-card-heading"><div><h2>Short Code &amp; Info folder</h2><p>These guides and videos are visible on customer and agent storefronts.</p></div><span className="admin-config-badge">{items.length} items</span></div>
   {items.map(item=><article className={`admin-published-update help-accent-${item.accent_network??'general'}`} key={item.id}><header><div><span>{item.kind==='video'?'VIDEO TUTORIAL':'WRITTEN GUIDE'} · {(item.accent_network??'general').toUpperCase()}</span><h3>{item.title}</h3></div><span className={`admin-update-state ${item.is_active?'active':'inactive'}`}>{item.is_active?'PUBLISHED':'HIDDEN'}</span></header><p>{item.message}</p><div className="admin-update-actions"><button onClick={()=>edit(item)}><Pencil size={15}/> Edit</button><button className="delete" onClick={()=>void remove(item)}><Trash2 size={15}/> Delete</button></div></article>)}
   {!items.length&&<p className="admin-empty">No guides yet. Add a written guide or tutorial above.</p>}
  </section>
 </div>;
}
