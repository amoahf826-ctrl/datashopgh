import { useEffect, useState } from 'react';
import type { SupabaseClient } from '@supabase/supabase-js';
import { ImagePlus, RefreshCw, Save, Trash2 } from 'lucide-react';

type Slot = 'airtime' | 'result_checker';
type Images = Record<Slot, string>;
const emptyImages: Images = { airtime: '', result_checker: '' };
const bucket = 'public-storefront-service-images';

export default function StorefrontServiceImagesAdmin({ client, notify }: { client: SupabaseClient; notify: (message: string) => void }) {
  const [images, setImages] = useState<Images>(emptyImages);
  const [files, setFiles] = useState<Partial<Record<Slot, File>>>({});
  const [previews, setPreviews] = useState<Partial<Record<Slot, string>>>({});
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState<Slot | null>(null);

  async function load() {
    setLoading(true);
    const { data, error } = await client.from('platform_settings').select('value').eq('key', 'storefront_service_card_images').maybeSingle();
    setLoading(false);
    if (error) { notify(`Could not load storefront card images: ${error.message}`); return; }
    setImages({ airtime: String(data?.value?.airtime ?? ''), result_checker: String(data?.value?.result_checker ?? '') });
  }
  useEffect(() => { void load(); }, [client]);
  useEffect(() => {
    const next: Partial<Record<Slot, string>> = {};
    for (const slot of ['airtime', 'result_checker'] as const) if (files[slot]) next[slot] = URL.createObjectURL(files[slot]!);
    setPreviews(next);
    return () => Object.values(next).forEach(url => URL.revokeObjectURL(url));
  }, [files]);

  async function save(slot: Slot) {
    const file = files[slot];
    if (!file) return;
    if (file && (!/^image\/(jpeg|png|webp|gif)$/.test(file.type) || file.size > 3 * 1024 * 1024)) {
      notify('Choose a JPG, PNG, WEBP, or GIF image no larger than 3MB.');
      return;
    }
    setSaving(slot);
    let uploadedPath = '';
    let imageUrl = images[slot];
    if (file) {
      uploadedPath = `${slot}/${crypto.randomUUID()}-${file.name.replace(/[^a-zA-Z0-9._-]/g, '_')}`;
      const { error: uploadError } = await client.storage.from(bucket).upload(uploadedPath, file, { contentType: file.type, upsert: false });
      if (uploadError) { setSaving(null); notify(`Image upload failed: ${uploadError.message}`); return; }
      imageUrl = client.storage.from(bucket).getPublicUrl(uploadedPath).data.publicUrl;
    }
    const next = { ...images, [slot]: imageUrl };
    const { error } = await client.from('platform_settings').update({ value: next }).eq('key', 'storefront_service_card_images');
    setSaving(null);
    if (error) {
      if (uploadedPath) await client.storage.from(bucket).remove([uploadedPath]);
      notify(`Could not save the storefront picture: ${error.message}`);
      return;
    }
    const oldUrl = images[slot];
    if (oldUrl && oldUrl !== imageUrl) {
      const marker = `/storage/v1/object/public/${bucket}/`;
      const oldPath = oldUrl.split(marker)[1]?.split('?')[0];
      if (oldPath) await client.storage.from(bucket).remove([decodeURIComponent(oldPath)]);
    }
    setImages(next);
    setFiles(current => ({ ...current, [slot]: undefined }));
    notify('Storefront card picture updated.');
  }

  async function remove(slot: Slot) {
    setSaving(slot);
    const next = { ...images, [slot]: '' };
    const { error } = await client.from('platform_settings').update({ value: next }).eq('key', 'storefront_service_card_images');
    setSaving(null);
    if (error) { notify(`Could not remove the storefront picture: ${error.message}`); return; }
    const marker = `/storage/v1/object/public/${bucket}/`;
    const oldPath = images[slot].split(marker)[1]?.split('?')[0];
    if (oldPath) await client.storage.from(bucket).remove([decodeURIComponent(oldPath)]);
    setImages(next);
    setFiles(current => ({ ...current, [slot]: undefined }));
    notify('Storefront card picture removed.');
  }

  const cards: Array<{ slot: Slot; title: string; description: string }> = [
    { slot: 'airtime', title: 'Airtime', description: 'Picture for the Main Storefront airtime card.' },
    { slot: 'result_checker', title: 'BECE & WASSCE', description: 'Picture for the Main Storefront voucher card.' },
  ];

  return <div className="storefront-service-images-admin"><section className="admin-card"><div className="admin-card-heading"><div><h2>Main Storefront Card Pictures</h2><p>Set the images customers see on the Airtime and BECE/WASSCE cards.</p></div><button className="admin-refresh-button" type="button" onClick={() => void load()} disabled={loading}><RefreshCw size={15}/> Refresh</button></div>
    <div className="storefront-service-image-grid">{cards.map(card => <article className="storefront-service-image-card" key={card.slot}><div className="storefront-service-image-preview">{previews[card.slot]||images[card.slot] ? <img src={previews[card.slot]||images[card.slot]} alt={`${card.title} picture preview`}/> : <ImagePlus size={34}/>}</div><div className="storefront-service-image-copy"><h3>{card.title}</h3><p>{card.description}</p><label>Choose picture<input type="file" accept="image/jpeg,image/png,image/webp,image/gif" disabled={loading||saving!==null} onChange={event=>setFiles(current=>({...current,[card.slot]:event.target.files?.[0]}))}/><small>JPG, PNG, WEBP, or GIF · maximum 3MB</small></label><div className="storefront-service-image-actions"><button type="button" className="admin-save-button" disabled={loading||saving!==null||!files[card.slot]} onClick={()=>void save(card.slot)}><Save size={15}/>{saving===card.slot?'Saving…':'Save picture'}</button>{images[card.slot]&&<button type="button" className="admin-action" disabled={loading||saving!==null} onClick={()=>void remove(card.slot)}><Trash2 size={15}/> Remove</button>}</div></div></article>)}</div>
  </section></div>;
}
