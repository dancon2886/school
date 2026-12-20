import type { OrgSettings, OrgType } from './org'

export interface BylawsInput {
  orgName: string
  purpose: string
  memberWord: string
  qualification: string
  termYears: number
  viceChair: boolean
  duesKind: 'monthly' | 'yearly' | 'none'
  duesAmount: number
  joinFee: number
  fiscalStartMonth: number
  meetingMonth: number
  quorumHalf: boolean
  happyAmount: number
  sadAmount: number
  arrearsMonths: number
  effectiveDate: string
}

const PURPOSE: Record<OrgType, string> = {
  alumni: '회원 상호 간의 친목을 도모하고 모교의 발전에 이바지하는 것',
  club: '같은 취미를 가진 회원들이 함께 활동하며 친목을 도모하는 것',
  gye: '회원 상호 간의 친목을 도모하고 경조사에 서로 돕는 것',
  religion: '신앙 안에서 회원 상호 간의 교제와 봉사를 실천하는 것',
  parents: '학부모 상호 간의 교류를 통해 자녀의 건강한 학교생활을 돕는 것',
  work: '전·현직 동료 간의 친목을 도모하고 서로 돕는 것',
  other: '회원 상호 간의 친목을 도모하고 서로 돕는 것',
}
const QUALIFICATION: Record<OrgType, string> = {
  alumni: '모교를 졸업했거나 함께 수학한 사람',
  club: '이 모임의 목적에 찬성하는 사람',
  gye: '기존 회원의 소개를 받은 사람',
  religion: '이 공동체에 소속된 사람',
  parents: '재학생의 학부모 또는 보호자',
  work: '해당 직장에 근무했거나 근무 중인 사람',
  other: '이 모임의 목적에 찬성하는 사람',
}

export function defaultBylawsInput(org: OrgSettings, today = new Date()): BylawsInput {
  const pad = (n: number) => String(n).padStart(2, '0')
  return {
    orgName: org.org_name,
    purpose: (PURPOSE[org.org_type] ?? PURPOSE.other).replace(/^회원/, org.member_word || '회원'),
    memberWord: org.member_word || '회원',
    qualification: QUALIFICATION[org.org_type] ?? QUALIFICATION.other,
    termYears: 2,
    viceChair: false,
    duesKind: org.org_type === 'gye' ? 'monthly' : 'yearly',
    duesAmount: org.org_type === 'gye' ? 30000 : 50000,
    joinFee: 0,
    fiscalStartMonth: 1,
    meetingMonth: 12,
    quorumHalf: false,
    happyAmount: 100000,
    sadAmount: 100000,
    arrearsMonths: 6,
    effectiveDate: `${today.getFullYear()}-${pad(today.getMonth() + 1)}-${pad(today.getDate())}`,
  }
}

/** 받침 있으면 a, 없으면 b (한글이 아니면 a(b)) */
export function josa(word: string, a: string, b: string): string {
  const c = word.trim().slice(-1)
  const code = c.charCodeAt(0) - 0xac00
  if (code < 0 || code > 11171) return `${word}${a}(${b})`
  return word + ((code % 28 !== 0) ? a : b)
}

const won = (n: number) => `${Math.max(0, Math.round(n)).toLocaleString('ko-KR')}원`
function dateKo(iso: string): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(iso)
  return m ? `${Number(m[1])}년 ${Number(m[2])}월 ${Number(m[3])}일` : '20○○년 ○월 ○일'
}

/** 입력값으로 회칙 초안(일반 글)을 만든다. 법률 자문이 아니라 출발점이다. */
export function buildBylaws(i: BylawsInput): string {
  const name = i.orgName.trim() || '우리 모임'
  const w = i.memberWord.trim() || '회원'
  const wn = josa(w, '은', '는')
  const wi = josa(w, '이', '가')
  const fiscalEnd = i.fiscalStartMonth === 1 ? 12 : i.fiscalStartMonth - 1
  const fiscal = i.fiscalStartMonth === 1
    ? '매년 1월 1일부터 12월 31일까지'
    : `매년 ${i.fiscalStartMonth}월 1일부터 다음 해 ${fiscalEnd}월 말일까지`
  const officers = ['회장 1명', ...(i.viceChair ? ['부회장 1명'] : []), '총무 1명', '감사 1명']
  const duesLine = i.duesKind === 'none'
    ? '회비는 따로 정하지 않고, 행사가 있을 때 참석자가 나누어 낸다.'
    : `${wn} ${i.duesKind === 'monthly' ? `매달 ${won(i.duesAmount)}` : `매년 ${won(i.duesAmount)}`}의 회비를 낸다.${i.joinFee > 0 ? ` 처음 가입할 때 입회비 ${won(i.joinFee)}을 낸다.` : ''}`
  const quorum = i.quorumHalf
    ? `총회는 재적 ${w} 과반수 출석으로 열고, 출석 ${w} 과반수 찬성으로 의결한다. 다만 회칙 개정은 출석 ${w} 3분의 2 이상 찬성으로 한다.`
    : `총회는 ${josa(`출석한 ${w}`, "으로", "로")} 열고, 출석 ${w} 과반수 찬성으로 의결한다. 다만 회칙 개정은 출석 ${w} 3분의 2 이상 찬성으로 한다.`

  let n = 0
  const art = (title: string, ...lines: string[]) => {
    n += 1
    const body = lines.length === 1 ? ` ${lines[0]}` : '\n' + lines.map((l, k) => `  ${'①②③④⑤⑥⑦⑧⑨'[k]} ${l}`).join('\n')
    return `제${n}조(${title})${body}`
  }
  const list = (title: string, lead: string, items: string[]) => {
    n += 1
    return `제${n}조(${title}) ${lead}\n` + items.map((l, k) => `  ${k + 1}. ${l}`).join('\n')
  }
  const ch = (no: number, title: string) => `\n제${no}장 ${title}\n`

  return [
    `${name} 회칙`,
    ch(1, '총칙'),
    art('명칭', `이 모임은 「${name}」(이하 "본회"라 한다)라 한다.`),
    art('목적', `본회는 ${josa(i.purpose.trim().replace(/[.。]$/, ''), '을', '를')} 목적으로 한다.`),
    list('사업', '본회는 목적을 이루기 위해 다음 활동을 한다.', ['정기 모임과 행사', `${w} 경조사 참여와 지원`, '그 밖에 총회에서 정한 활동']),
    ch(2, w),
    art('자격', `${wn} ${josa(i.qualification.trim(), '으로서', '로서')} 본회의 목적에 찬성하고 가입을 신청한 사람으로 한다.`),
    art('가입', '가입은 앱(또는 신청서)으로 신청하고, 운영진의 승인으로 확정한다.', `가입한 ${w}의 이름과 연락처는 ${w}끼리 친목 목적으로만 쓰며 밖으로 알리지 않는다.`),
    art('권리와 의무', `${wn} 총회에서 의결권과 선거권을 가지며 본회의 장부를 열람할 수 있다.`, `${wn} 회칙을 지키고 회비를 내야 한다.`),
    art('탈퇴와 제명', `${wn} 언제든지 탈퇴할 수 있다. 이미 낸 회비는 돌려주지 않는다.`, `탈퇴한 ${w}의 개인정보는 지체 없이 파기하고, 회계 기록에는 이름을 가려 남긴다.`, '본회의 명예를 크게 떨어뜨린 사람은 총회 의결로 제명할 수 있다.'),
    ch(3, '임원'),
    art('임원', `본회에 다음 임원을 둔다: ${officers.join(', ')}.`),
    art('선출과 임기', '임원은 정기총회에서 선출한다.', `임원의 임기는 ${i.termYears}년으로 하며, 연임할 수 있다.`, '임원이 임기 중에 그만두면 운영진 회의에서 후임을 정하고, 다음 총회에서 승인받는다. 후임의 임기는 전임자의 남은 기간으로 한다.'),
    art('임원의 일',
      '회장은 본회를 대표하고 회의를 주재한다.',
      ...(i.viceChair ? ['부회장은 회장을 돕고, 회장이 일할 수 없을 때 대신한다.'] : []),
      '총무는 회비 수납·지출, 장부 정리, 연락 업무를 맡는다.',
      '감사는 연 1회 이상 회계와 업무를 감사하고 총회에 보고한다.'),
    art('인수인계', '임원이 바뀌면 앞 임원은 장부, 통장·카드, 진행 중인 일을 다음 임원에게 빠짐없이 넘긴다.', '통장 명의 변경 등 은행 업무는 인수인계 후 1개월 안에 마친다.'),
    ch(4, '회의'),
    art('총회', `정기총회는 매년 ${i.meetingMonth}월에 열고, 필요하면 회장이 임시총회를 연다.`, `${w} 5분의 1 이상이 요구하면 회장은 임시총회를 열어야 한다.`),
    art('의결', quorum),
    list('의결 사항', '총회는 다음 사항을 의결한다.', ['회칙 개정', '임원 선출', '결산 승인과 다음 해 계획', '회비 금액 변경', '그 밖에 중요한 사항']),
    ch(5, '재정'),
    art('재원', '본회의 재정은 회비, 찬조금, 그 밖의 수입으로 한다.'),
    art('회비', duesLine, `회비를 ${i.arrearsMonths}개월 넘게 내지 않은 ${w}에게는 경조금 지급을 미룰 수 있다.`),
    art('회계연도', `회계연도는 ${fiscal}로 한다.`),
    art('장부와 공개', '모든 수입과 지출은 장부(앱)에 기록하고, 지출에는 영수증이나 증빙을 붙인다.', `장부와 영수증은 ${wi} 언제든지 볼 수 있게 공개한다.`, '총무는 회계연도가 끝나면 결산을 정리해 감사의 확인을 받고 총회에 보고한다.'),
    ch(6, '경조사'),
    art('경조금', `${w} 본인의 경사(결혼 등)에는 ${won(i.happyAmount)}을 지급한다.`, `${w} 본인·배우자·부모의 상(喪)에는 ${won(i.sadAmount)}과 조화 또는 조기를 보낸다.`, '그 밖의 경조사는 운영진 회의에서 정한다.'),
    art('알림', `경조사는 ${w} 누구나 앱에 올릴 수 있고, 운영진이 확인한 뒤 전체에 알린다.`),
    ch(7, '부칙'),
    art('시행일', `이 회칙은 ${dateKo(i.effectiveDate)}부터 시행한다.`),
    art('그 밖의 사항', '이 회칙에 없는 사항은 운영진 회의에서 정하고, 다음 총회에서 보고한다.'),
  ].join('\n')
}
