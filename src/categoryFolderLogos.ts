type Category = { id: string; network: string; name: string; image_url?: string | null };
type Subcategory = { category_id: string; name: string; is_active: boolean; image_url?: string | null };
export type FolderLogos = Record<string, string | undefined>;

export function categoryFolderLogos(categories: Category[], subcategories: Subcategory[]): FolderLogos {
  const result: FolderLogos = {};
  for (const network of ['MTN', 'AT', 'Telecel']) {
    const parents = categories.filter(category => category.network === network);
    const children = subcategories.filter(sub => sub.is_active && parents.some(parent => parent.id === sub.category_id));
    const findChild = (pattern: RegExp) => children.find(sub => pattern.test(sub.name));
    const parentOf = (sub?: Subcategory) => parents.find(parent => parent.id === sub?.category_id);
    const express = network === 'MTN' ? findChild(/xpress|express/i) : undefined;
    const bigTime = network === 'AT' ? findChild(/big[\s-]*time/i) : undefined;
    const ishare = network === 'AT' ? findChild(/i[\s-]*share/i) : undefined;
    const standard = children.find(sub => !/xpress|express|big[\s-]*time/i.test(sub.name));
    const parent = parentOf(ishare || standard) || parents[0];
    result[network + ':standard'] = parent?.image_url || (network === 'AT' ? ishare?.image_url : standard?.image_url) || undefined;
    result[network + ':express'] = express?.image_url || undefined;
    result[network + ':bigtime'] = bigTime?.image_url || undefined;
  }
  return result;
}
