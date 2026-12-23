import type { CSSProperties } from 'react';

export type PlanCardAppearance = { background_color: string | null; image_url: string | null };
export type PlanCardAppearances = Record<string, PlanCardAppearance>;

export function planCardStyle(appearance?: PlanCardAppearance): CSSProperties | undefined {
  if (!appearance) return undefined;
  const color = /^#[0-9a-f]{6}$/i.test(appearance.background_color ?? '') ? appearance.background_color! : '#243f78';
  const rgb = [1, 3, 5].map(i => parseInt(color.slice(i, i + 2), 16));
  const linear = rgb.map(v => { const c = v / 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; });
  const luminance = 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2];
  const foreground = appearance.image_url || luminance < 0.179 ? '#ffffff' : '#111827';
  return {
    '--plan-card-text': foreground,
    backgroundColor: color,
    backgroundImage: appearance.image_url ? `linear-gradient(0deg, rgba(0,0,0,.68), rgba(0,0,0,.38)), url(${JSON.stringify(appearance.image_url)})` : 'none',
    backgroundSize: 'cover',
    backgroundPosition: 'center',
    color: foreground,
  } as CSSProperties;
}
