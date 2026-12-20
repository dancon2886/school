import type { OrgSettings } from './org'

/** 개인정보 수집·이용 동의서 버전. 내용을 바꾸면 버전도 올려주세요(가입 시 DB 에 기록됨). */
export const PRIVACY_CONSENT_VERSION = 'v4-2026-12'

/** 동의서 내용. 모임 이름·회원 호칭·회원 구분 항목은 [관리자 설정 > 모임 정보]를 따른다 */
export function privacyConsentItems(
  org: Pick<OrgSettings, 'org_name' | 'member_word' | 'group1_label' | 'group1_required' | 'group2_label'>,
  opts: { kakao?: boolean } = {},
): { title: string; body: string }[] {
  const required = ['이름', ...(opts.kakao ? ['카카오 계정 회원번호'] : ['아이디 또는 이메일']), ...(org.group1_label && org.group1_required ? [org.group1_label] : [])]
  const optional = [
    ...(opts.kakao ? ['카카오 계정 이메일·닉네임·프로필 사진'] : []),
    ...(org.group1_label && !org.group1_required ? [org.group1_label] : []),
    ...(org.group2_label ? [org.group2_label] : []),
    '휴대전화 번호', '생일(양력·음력)', '주소', '직장·직함', '환급용 계좌',
  ]
  const shown = ['이름', ...(org.group1_label ? [org.group1_label] : []), ...(org.group2_label ? [org.group2_label] : []), '직장']
  return [
    { title: '수집 항목', body: `(필수) ${required.join(', ')} / (선택) ${optional.join(', ')}` },
    {
      title: '수집·이용 목적',
      body: `${org.org_name} ${org.member_word} 여부 확인 및 회원 관리, 회비 납부 확인 및 회계 관리, 공지·행사·경조사 안내`,
    },
    {
      title: '보유·이용 기간',
      body:
        '회원 탈퇴 시까지. 탈퇴하면 개인정보는 지체 없이 파기합니다. ' +
        '다만 회비 납부 등 회계 기록은 모임 회계의 투명성을 위해 이름을 "탈퇴회원-XXXXXX" 형태로 익명화하여 보존합니다.',
    },
    {
      title: '공개 범위',
      body:
        `${shown.join('·')}은 승인된 회원에게 보이고, 생일(월·일)은 홈 화면 「이번 달 생일」로 보일 수 있습니다(내 정보에서 끌 수 있음). 연락처·계좌번호·태어난 해는 본인과 운영진(관리자·감사)만 볼 수 있으며, ` +
        '수입·지출 내역의 입금자명은 다른 회원에게 마스킹(예: 홍*동)되어 보입니다.',
    },
    { title: '동의를 거부할 권리', body: '동의를 거부할 수 있으나, 거부하면 회원가입을 할 수 없습니다.' },
  ]
}
