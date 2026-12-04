// MIT License - Copyright (c) fintonlabs.com
import { iconTint, iconUrl } from './itemIcons'

/** One of the item pictures (white on clear) in an item's colour, on a dark slot as the game shows it. */
export default function ItemIcon({ stem, color, size = 24, bare = false }: { stem: string; color: string; size?: number; bare?: boolean }) {
  const url = `url("${iconUrl(stem)}")`
  const pic = Math.round(size * (bare ? 1 : 0.8))
  return (
    <span
      aria-hidden
      data-icon={stem}
      className={bare ? 'inline-grid place-items-center shrink-0' : 'inline-grid place-items-center shrink-0 rounded-sm border border-line'}
      style={{ width: size, height: size, background: bare ? undefined : '#14161b' }}
    >
      <span
        style={{
          width: pic,
          height: pic,
          background: iconTint(color),
          maskImage: url,
          WebkitMaskImage: url,
          maskSize: 'contain',
          WebkitMaskSize: 'contain',
          maskRepeat: 'no-repeat',
          WebkitMaskRepeat: 'no-repeat',
          maskPosition: 'center',
          WebkitMaskPosition: 'center',
        }}
      />
    </span>
  )
}
