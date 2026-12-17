import type { AppRole } from '../lib/types'
import { ROLE_LABEL } from '../lib/roles'

export function RoleBadge({ role }: { role: AppRole | null }) {
  if (!role) return null
  return <span className={`badge badge-role-${role}`}>{ROLE_LABEL[role]}</span>
}
