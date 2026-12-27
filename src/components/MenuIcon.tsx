import type { LucideIcon } from 'lucide-react'
import {
  Bell, BookOpen, CalendarDays, ChartColumn, ClipboardList, Gem, House, Images, LayoutGrid, Megaphone,
  MessageSquareText, Ribbon, ScrollText, Settings, UserRound, Users, Vote, Wallet,
} from 'lucide-react'

/** 메뉴 주소 → 선 아이콘(모든 기기에서 같은 모양. 이모지는 휴대폰마다 달라 보여서 쓰지 않는다) */
const ICONS: Record<string, LucideIcon> = {
  '/': House,
  '/members': Users,
  '/dues': Wallet,
  '/finance': BookOpen,
  '/events': CalendarDays,
  '/notices': Megaphone,
  '/suggestions': MessageSquareText,
  '/polls': Vote,
  '/condolences': Ribbon,
  '/albums': Images,
  '/reports': ChartColumn,
  '/bylaws': ScrollText,
  '/meetings': ClipboardList,
  '/admin': Settings,
  '/me': UserRound,
  '/plan': Gem,
  '/menu': LayoutGrid,
  '/notifications': Bell,
}

export function MenuIcon({ path, size = 22, className }: { path: string; size?: number; className?: string }) {
  const Icon = ICONS[path] ?? LayoutGrid
  return <Icon size={size} strokeWidth={1.9} className={className} aria-hidden focusable={false} />
}
