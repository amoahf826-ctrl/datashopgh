import { useEffect, useState } from 'react';
import type { SupabaseClient } from '@supabase/supabase-js';
import { ImagePlus, Save, Trash2 } from 'lucide-react';
import { planCardStyle, type PlanCardAppearance, type PlanCardAppearances } from './planCardAppearance';

const networks = ['MTN', 'AT', 'Telecel'] as const;
type Subcategory = { id: string; name: string; category_id: string };
type Category = { id: string; network: string; name: string };
type Bundle = { id: string; network: string; size: string; category: string | null; subcategory: string | null };
const bucket = 'public-storefront-service-images';

export default function PlanCardAppearanceAdmin({ client, notify, onSaved }: {
  client: SupabaseClient; notify: (message: string) => void; onSaved: () => void;
}) {
  const [styles, setStyles] = useState<PlanCardAppearances>({});
  const [categories, setCategories] = useState<Category[]>([]);
  const [subcategories, setSubcategories] = useState<Subcategory[]>([]);
  const [bundles, setBundles] = useState<Bundle[]>([]);
  const [network, setNetwork] = useState<string>('MTN');
  const [sub, setSub] = useState('');
  const [bundle, setBundle] = useState('');
  const [mode, setMode] = useState<'color' | 'image'>('color');
  const [color, setColor] = useState('#ffcc00');
  const [file, setFile] = useState<File | null>(null);
  const [preview, setPreview] = useState('');
  const [busy, setBusy] = useState(false);
  const [loaded, setLoaded] = useState(false);
  const scope = bundle ? `bundle:${bundle}` : sub ? `subcategory:${sub}` : `network:${network}`;
  const current = styles[scope];

  useEffect(() => {
    let active = true;
    void Promise.all([
      client.from('plan_card_appearances').select('scope,background_color,image_url'),
      client.from('bundle_categories').select('id,network,name'),
      client.from('bundle_subcategories').select('id,category_id,name'),
      client.from('bundles').select('id,network,size,category,subcategory').order('price'),
    ]).then(([appearance, cats, subs, plans]) => {
      if (!active) return;
      if (appearance.error || cats.error || subs.error || plans.error) {
        notify('Could not load plan card settings. Check that the latest database migration is applied.');
        return;
      }
      setStyles(Object.fromEntries((appearance.data ?? []).map(row => [row.scope, row])));
      setCategories(cats.data ?? []);
      setSubcategories(subs.data ?? []);
      setBundles(plans.data ?? []);
      setLoaded(true);
    });
    return () => { active = false; };
  }, [client, notify]);

  useEffect(() => {
    setMode(current?.image_url ? 'image' : 'color');
    setColor(current?.background_color || '#ffcc00');
    setFile(null);
  }, [scope, current]);
  useEffect(() => {
    if (!file) { setPreview(''); return; }
    const url = URL.createObjectURL(file);
    setPreview(url);
    return () => URL.revokeObjectURL(url);
  }, [file]);

  async function save(reset = false) {
    if (!loaded || busy) return;
    if (!reset && mode === 'image' && !file && !current?.image_url) {
      notify('Choose a background image first.'); return;
    }
    if (!reset && mode === 'image' && file && (!/^image\/(jpeg|png|webp|gif)$/.test(file.type) || file.size > 3 * 1024 * 1024)) {
      notify('Choose a JPG, PNG, WEBP or GIF image up to 3 MB.'); return;
    }
    setBusy(true);
    let path = '';
    try {
      let url = mode === 'image' ? current?.image_url ?? null : null;
      if (!reset && mode === 'image' && file) {
        path = `plan-cards/${crypto.randomUUID()}-${file.name.replace(/[^a-zA-Z0-9._-]/g, '_')}`;
        const upload = await client.storage.from(bucket).upload(path, file, { contentType: file.type, upsert: false });
        if (upload.error) throw upload.error;
        url = client.storage.from(bucket).getPublicUrl(path).data.publicUrl;
      }
      const next: PlanCardAppearance = { background_color: color, image_url: url };
      const result = reset
        ? await client.from('plan_card_appearances').delete().eq('scope', scope)
        : await client.from('plan_card_appearances').upsert({ scope, ...next, updated_at: new Date().toISOString() });
      if (result.error) throw result.error;
      setStyles(previous => {
        const updated = { ...previous };
        if (reset) delete updated[scope]; else updated[scope] = next;
        return updated;
      });
      const marker = `/storage/v1/object/public/${bucket}/plan-cards/`;
      const old = current?.image_url?.split(marker)[1]?.split('?')[0];
      if (old && (reset || current?.image_url !== url)) {
        await client.storage.from(bucket).remove([`plan-cards/${decodeURIComponent(old)}`]);
      }
      setFile(null);
      onSaved();
      notify(reset ? 'Card appearance reset.' : 'Plan card appearance saved.');
    } catch (error) {
      if (path) await client.storage.from(bucket).remove([path]);
      notify(`Could not save card appearance: ${error instanceof Error ? error.message : String((error as { message?: string })?.message ?? error)}`);
    } finally { setBusy(false); }
  }
  const categoryIds = new Set(categories.filter(c => c.network === network).map(c => c.id));
  const options = subcategories.filter(s => categoryIds.has(s.category_id));
  const selectedSub = options.find(s => s.id === sub);
  const selectedCategory = categories.find(c => c.id === selectedSub?.category_id);
  const normalize = (value: string | null) => String(value ?? '').trim().toLowerCase();
  const plans = bundles.filter(b => b.network === network && (!selectedSub ||
    (normalize(b.category) === normalize(selectedCategory?.name ?? '') &&
      normalize(b.subcategory || b.network) === normalize(selectedSub.name))));
  const effectiveImage = mode === 'image' ? preview || current?.image_url || null : null;
  return <section className="admin-card plan-appearance-admin">
    <h2>Plan Card Appearance</h2>
    <p>Choose a default for each network. A subcategory setting overrides its network default.</p>
    <div className="plan-appearance-fields">
      <label>Network<select value={network} disabled={busy} onChange={e => { setNetwork(e.target.value); setSub(''); setBundle(''); }}>
        {networks.map(n => <option key={n} value={n}>{n}</option>)}
      </select></label>
      <label>Subcategory<select value={sub} disabled={busy} onChange={e => { setSub(e.target.value); setBundle(''); }}>
        <option value="">All plans in network</option>
        {options.map(s => <option key={s.id} value={s.id}>{s.name}</option>)}
      </select></label>
      <label>Individual plan<select value={bundle} disabled={busy} onChange={e => setBundle(e.target.value)}>
        <option value="">All plans in selection</option>
        {plans.map(b => <option key={b.id} value={b.id}>{b.size} · {b.subcategory || b.category || b.network} · {b.id}</option>)}
      </select></label>
      <label>Appearance<select value={mode} disabled={busy} onChange={e => setMode(e.target.value as 'color' | 'image')}>
        <option value="color">Solid color</option><option value="image">Background image</option>
      </select></label>
      {mode === 'color' ? <label>Card color<input type="color" value={color} onChange={e => setColor(e.target.value)}/></label>
        : <label>Upload image<input type="file" accept="image/jpeg,image/png,image/webp,image/gif" onChange={e => setFile(e.target.files?.[0] ?? null)}/><small>JPG, PNG, WEBP or GIF · up to 3 MB</small></label>}
    </div>
    <div className="plan-appearance-preview" style={planCardStyle({ background_color: color, image_url: effectiveImage })}>
      {!effectiveImage && mode === 'image' && <ImagePlus size={20}/>}
      <b>{plans.find(p => p.id === bundle)?.size || '1GB'} {sub ? options.find(s => s.id === sub)?.name : network}</b><span>Card preview</span><span className="plan-preview-button">Buy Now →</span>
    </div>
    <div className="storefront-service-image-actions">
      <button className="admin-save-button" disabled={!loaded || busy} onClick={() => void save()}><Save size={15}/> {busy ? 'Saving…' : 'Save appearance'}</button>
      <button className="admin-action" disabled={!loaded || busy || !current} onClick={() => void save(true)}><Trash2 size={15}/> Reset to default</button>
    </div>
  </section>;
}
