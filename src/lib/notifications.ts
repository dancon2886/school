/** 알림을 읽거나 지웠을 때 위쪽 종(안 읽은 수)을 다시 세게 한다 */
const EVENT = 'notifications-changed'

export function notifyNotificationsChanged() {
  window.dispatchEvent(new Event(EVENT))
}

export function onNotificationsChanged(fn: () => void): () => void {
  window.addEventListener(EVENT, fn)
  return () => window.removeEventListener(EVENT, fn)
}
