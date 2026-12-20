import { Navigate, Outlet, Route, Routes, useLocation } from 'react-router-dom'
import { AuthProvider, useAuth } from './lib/auth'
import { isSupabaseConfigured } from './lib/supabase'
import { MENU } from './lib/menu'
import { Layout } from './components/Layout'
import { ConfigMissingPage } from './pages/ConfigMissingPage'
import { LoginPage } from './pages/LoginPage'
import { SignupPage } from './pages/SignupPage'
import { ResetPasswordPage } from './pages/ResetPasswordPage'
import { PendingPage } from './pages/PendingPage'
import { DashboardPage } from './pages/DashboardPage'
import { MembersPage } from './pages/MembersPage'
import { AdminSettingsPage } from './pages/AdminSettingsPage'
import { MyPage } from './pages/MyPage'
import { MenuPage } from './pages/MenuPage'
import { ComingSoonPage } from './pages/ComingSoonPage'
import { NoticesPage } from './pages/NoticesPage'
import { EventsPage } from './pages/EventsPage'
import { SuggestionsPage } from './pages/SuggestionsPage'
import { PollsPage } from './pages/PollsPage'
import { CondolencesPage } from './pages/CondolencesPage'
import { AlbumsPage } from './pages/AlbumsPage'
import { DuesPage } from './pages/DuesPage'
import { ReportsPage } from './pages/ReportsPage'
import { OrgProvider } from './lib/org'
import { DisplayProvider } from './lib/display'
import { TextSizePrompt } from './components/TextSize'
import { DuesLinkPage } from './pages/DuesLinkPage'
import { NotificationsPage } from './pages/NotificationsPage'
import { FinancePage } from './pages/FinancePage'
import { MenuSettingsProvider } from './lib/menuSettings'
import { MenuGate } from './components/MenuGate'
import { HandoverPage } from './pages/HandoverPage'
import { BylawsPage } from './pages/BylawsPage'
import { MeetingsPage } from './pages/MeetingsPage'
import { NewOrgPage } from './pages/NewOrgPage'
import { PlanPage } from './pages/PlanPage'
import { LegalPage } from './pages/LegalPage'
import { IntroPage } from './pages/IntroPage'

function FullScreenLoading() {
  return (
    <div className="center-screen">
      <div className="spinner" aria-label="불러오는 중" />
    </div>
  )
}

const AFTER_LOGIN_KEY = 'afterLogin'

/** 로그인 + 승인된 회원만 통과 */
function RequireApproved() {
  const { loading, session, role, passwordRecovery } = useAuth()
  const location = useLocation()
  if (loading) return <FullScreenLoading />
  if (!session) {
    // 카톡 링크(/notices?id=… 등)로 왔으면 로그인 뒤 그 화면으로 돌아간다
    if (location.pathname !== '/') sessionStorage.setItem(AFTER_LOGIN_KEY, location.pathname + location.search)
    return <Navigate to="/login" replace />
  }
  if (passwordRecovery) return <Navigate to="/reset-password" replace />
  if (!role) return <Navigate to="/pending" replace />
  return <Outlet />
}

/** 로그인만 확인(승인 대기 화면용) */
function RequireSession() {
  const { loading, session } = useAuth()
  if (loading) return <FullScreenLoading />
  if (!session) return <Navigate to="/login" replace />
  return <Outlet />
}

function AppRoutes() {
  return (
    <Routes>
      <Route path="/login" element={<LoginPage />} />
      {/* 로그인 없이 링크로 보는 내 회비(열쇠는 서버가 확인) */}
      <Route path="/d/:token" element={<DuesLinkPage />} />
      <Route path="/signup" element={<SignupPage />} />
      {/* 회원 초대 링크 */}
      <Route path="/join/:code" element={<SignupPage />} />
      {/* 새 모임 만들기(총무 계정부터) */}
      <Route path="/start" element={<SignupPage />} />
      <Route path="/reset-password" element={<ResetPasswordPage />} />
      <Route path="/intro" element={<IntroPage />} />
      <Route path="/terms" element={<LegalPage kind="terms" />} />
      <Route path="/privacy" element={<LegalPage kind="privacy" />} />

      <Route element={<RequireSession />}>
        <Route path="/pending" element={<PendingPage />} />
        <Route path="/new-org" element={<NewOrgPage />} />
      </Route>

      <Route element={<RequireApproved />}>
        <Route element={<MenuSettingsProvider><Layout /></MenuSettingsProvider>}>
          <Route index element={<DashboardPage />} />
          <Route path="/members" element={<MembersPage />} />
          <Route path="/admin" element={<AdminSettingsPage />} />
          <Route path="/me" element={<MyPage />} />
          <Route path="/menu" element={<MenuPage />} />
          <Route path="/notifications" element={<NotificationsPage />} />
          <Route path="/dues" element={<DuesPage />} />
          <Route path="/finance" element={<MenuGate menuKey="finance"><FinancePage /></MenuGate>} />
          <Route path="/notices" element={<MenuGate menuKey="notices"><NoticesPage /></MenuGate>} />
          <Route path="/events" element={<MenuGate menuKey="events"><EventsPage /></MenuGate>} />
          <Route path="/suggestions" element={<SuggestionsPage />} />
          <Route path="/polls" element={<MenuGate menuKey="polls"><PollsPage /></MenuGate>} />
          <Route path="/condolences" element={<MenuGate menuKey="condolences"><CondolencesPage /></MenuGate>} />
          <Route path="/albums/:albumId?" element={<MenuGate menuKey="albums"><AlbumsPage /></MenuGate>} />
          <Route path="/reports" element={<MenuGate menuKey="reports"><ReportsPage /></MenuGate>} />
          <Route path="/handover" element={<HandoverPage />} />
          <Route path="/plan" element={<PlanPage />} />
          <Route path="/bylaws" element={<BylawsPage />} />
          <Route path="/meetings" element={<MeetingsPage />} />
          {MENU.filter((m) => m.comingSoon).map((m) => (
            <Route key={m.path} path={m.path} element={<ComingSoonPage item={m} />} />
          ))}
          <Route path="*" element={<Navigate to="/" replace />} />
        </Route>
      </Route>
    </Routes>
  )
}

export function App() {
  if (!isSupabaseConfigured) return <ConfigMissingPage />
  return (
    <AuthProvider>
      <OrgProvider>
        <DisplayProvider>
          <AppRoutes />
          <TextSizePrompt />
        </DisplayProvider>
      </OrgProvider>
    </AuthProvider>
  )
}
