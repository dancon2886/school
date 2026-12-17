-- =====================================================================
-- 업데이트: 회비 부과 · 은행 거래내역 올리기 · 입금 매칭
-- ---------------------------------------------------------------------
-- 이미 setup.sql 을 실행한 경우 이 파일만 SQL Editor 에서 실행합니다.
-- 여러 번 실행해도 안전합니다(create or replace).
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1) 회비 부과: 현재 회비 기준(금액)으로 승인된 회원 전원에게 부과
--    이미 부과된 회원은 건너뛴다. p_member_ids 를 주면 그 회원들만
-- ---------------------------------------------------------------------
create or replace function public.generate_dues_assessments(
  p_dues_type_id uuid,
  p_fiscal_year int,
  p_period_label text default '',
  p_member_ids uuid[] default null
)
returns int
language plpgsql security definer set search_path = ''
as $$
declare
  pol public.dues_policies%rowtype;
  v_count int;
begin
  if not public.is_admin() then
    raise exception '관리자만 회비를 부과할 수 있습니다.' using errcode = '42501';
  end if;

  select * into pol from public.dues_policies
   where dues_type_id = p_dues_type_id and fiscal_year = p_fiscal_year
     and superseded_at is null and deleted_at is null;
  if not found then
    raise exception '%년 회비 금액이 아직 정해지지 않았습니다. 먼저 금액을 입력하세요.', p_fiscal_year
      using errcode = 'P0001';
  end if;
  if pol.amount <= 0 then
    raise exception '금액이 0원인 회비는 부과할 수 없습니다.' using errcode = 'P0001';
  end if;

  insert into public.dues_assessments
    (member_id, dues_type_id, policy_id, fiscal_year, period_label, amount, due_date, created_by)
  select m.id, p_dues_type_id, pol.id, p_fiscal_year, coalesce(p_period_label, ''), pol.amount, pol.due_date,
         public.current_member_id()
    from public.members m
   where m.status = 'approved' and m.deleted_at is null
     and (p_member_ids is null or m.id = any (p_member_ids))
     and not exists (
       select 1 from public.dues_assessments a
        where a.member_id = m.id and a.dues_type_id = p_dues_type_id
          and a.fiscal_year = p_fiscal_year and a.period_label = coalesce(p_period_label, '')
          and a.deleted_at is null);
  get diagnostics v_count = row_count;
  return v_count;
end
$$;

-- ---------------------------------------------------------------------
-- 2) 은행 거래내역 올리기
--    p_rows: [{row_no, occurred_at, direction, amount, counterparty_name, balance_after, description, raw}]
--    - 중복 검사: 거래일시·금액·입금자명·거래후잔액 해시(트리거가 계산)가 같으면 건너뜀
--    - 잔액이 없는 행은 중복 검사를 할 수 없으므로 오류로 남김
--    - 결산이 잠긴 기간의 행은 오류로 남김(다른 행은 계속 처리)
-- ---------------------------------------------------------------------
create or replace function public.import_bank_transactions(
  p_file_name text,
  p_bank_name text,
  p_file_sha256 text,
  p_rows jsonb
)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_import_id uuid;
  r jsonb;
  v_row_no int := 0;
  v_txn_id uuid;
  v_status public.import_row_status;
  v_err text;
  v_occurred timestamptz;
  v_direction public.txn_direction;
  v_amount bigint;
  v_name text;
  v_balance bigint;
  v_hash text;
  n_ins int := 0;
  n_dup int := 0;
  n_err int := 0;
  v_ids uuid[] := '{}';
begin
  if not public.is_admin() then
    raise exception '관리자만 거래내역을 올릴 수 있습니다.' using errcode = '42501';
  end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception '올릴 거래가 없습니다.' using errcode = 'P0001';
  end if;
  if jsonb_array_length(p_rows) > 5000 then
    raise exception '한 번에 5,000건까지 올릴 수 있습니다. 기간을 나눠 주세요.' using errcode = 'P0001';
  end if;

  insert into public.transaction_imports (file_name, file_sha256, bank_name, status, total_rows, uploaded_by)
  values (coalesce(nullif(btrim(p_file_name), ''), '거래내역'), p_file_sha256, p_bank_name, 'processing',
          jsonb_array_length(p_rows), public.current_member_id())
  returning id into v_import_id;

  for r in select * from jsonb_array_elements(p_rows) loop
    v_row_no := coalesce((r ->> 'row_no')::int, v_row_no + 1);
    v_txn_id := null;
    v_err := null;
    v_occurred := null; v_direction := null; v_amount := null; v_name := null; v_balance := null; v_hash := null;
    begin
      v_occurred := (r ->> 'occurred_at')::timestamptz;
      v_direction := (r ->> 'direction')::public.txn_direction;
      v_amount := (r ->> 'amount')::bigint;
      v_name := nullif(btrim(r ->> 'counterparty_name'), '');
      v_balance := (r ->> 'balance_after')::bigint;

      if v_occurred is null or v_direction is null or v_amount is null then
        raise exception '거래일시·입출금 구분·금액을 읽을 수 없습니다.';
      end if;
      if v_amount <= 0 then
        raise exception '금액이 0원 이하입니다.';
      end if;
      if v_balance is null then
        raise exception '거래 후 잔액이 없어 중복 검사를 할 수 없습니다.';
      end if;

      v_hash := public.compute_transaction_hash(v_occurred, v_direction, v_amount, v_name, v_balance);
      if exists (select 1 from public.transactions where dedupe_hash = v_hash) then
        v_status := 'duplicate';
        select id into v_txn_id from public.transactions where dedupe_hash = v_hash;
      else
        insert into public.transactions
          (occurred_at, direction, amount, counterparty_name, balance_after, description, import_id, source, created_by)
        values
          (v_occurred, v_direction, v_amount, v_name, v_balance,
           nullif(btrim(r ->> 'description'), ''), v_import_id, 'csv', public.current_member_id())
        returning id into v_txn_id;
        v_status := 'inserted';
        v_ids := v_ids || v_txn_id;
      end if;
    exception when others then
      v_status := 'error';
      v_err := sqlerrm;
      v_txn_id := null;
    end;

    insert into public.transaction_import_rows
      (import_id, row_no, raw, occurred_at, direction, amount, counterparty_name, balance_after,
       dedupe_hash, status, error_message, transaction_id)
    values
      (v_import_id, v_row_no, r -> 'raw', v_occurred, v_direction, v_amount, v_name, v_balance,
       v_hash, v_status, v_err, v_txn_id);

    case v_status
      when 'inserted' then n_ins := n_ins + 1;
      when 'duplicate' then n_dup := n_dup + 1;
      else n_err := n_err + 1;
    end case;
  end loop;

  update public.transaction_imports
     set status = 'completed', inserted_rows = n_ins, duplicate_rows = n_dup, error_rows = n_err,
         completed_at = now()
   where id = v_import_id;

  return jsonb_build_object(
    'import_id', v_import_id, 'inserted', n_ins, 'duplicates', n_dup, 'errors', n_err,
    'transaction_ids', to_jsonb(v_ids));
end
$$;

-- ---------------------------------------------------------------------
-- 3) 입금 매칭: 입금 1건을 회원의 회비 부과 건(여러 개 가능)에 배분
--    p_allocations: [{assessment_id, amount}]
--    거래에 회원·분류('회비')를 기록하고, 입금자명이 실명과 다르면 별칭으로 저장해
--    다음 업로드 때 자동으로 같은 회원을 추천한다.
-- ---------------------------------------------------------------------
create or replace function public.allocate_payment(
  p_transaction_id uuid,
  p_member_id uuid,
  p_allocations jsonb,
  p_save_alias boolean default true
)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  t public.transactions%rowtype;
  m public.members%rowtype;
  a jsonb;
  v_name text;
begin
  if not public.is_admin() then
    raise exception '관리자만 입금을 매칭할 수 있습니다.' using errcode = '42501';
  end if;

  select * into t from public.transactions where id = p_transaction_id and deleted_at is null;
  if not found then
    raise exception '거래를 찾을 수 없습니다.' using errcode = 'P0001';
  end if;
  select * into m from public.members where id = p_member_id and deleted_at is null;
  if not found then
    raise exception '회원을 찾을 수 없습니다.' using errcode = 'P0001';
  end if;

  for a in select * from jsonb_array_elements(coalesce(p_allocations, '[]'::jsonb)) loop
    if not exists (
      select 1 from public.dues_assessments d
       where d.id = (a ->> 'assessment_id')::uuid and d.member_id = p_member_id and d.deleted_at is null
    ) then
      raise exception '선택한 회원의 회비 부과 건이 아닙니다.' using errcode = 'P0001';
    end if;
    if coalesce((a ->> 'amount')::bigint, 0) <= 0 then
      continue;
    end if;
    -- 같은 입금·같은 부과 건에 이미 배분이 있으면 금액을 더한다
    if exists (select 1 from public.payment_allocations p
                where p.transaction_id = p_transaction_id
                  and p.assessment_id = (a ->> 'assessment_id')::uuid and p.deleted_at is null) then
      update public.payment_allocations p set amount = p.amount + (a ->> 'amount')::bigint
       where p.transaction_id = p_transaction_id
         and p.assessment_id = (a ->> 'assessment_id')::uuid and p.deleted_at is null;
    else
      insert into public.payment_allocations (transaction_id, assessment_id, amount, created_by)
      values (p_transaction_id, (a ->> 'assessment_id')::uuid, (a ->> 'amount')::bigint, public.current_member_id());
    end if;
  end loop;

  -- 거래에 회원·분류 기록(결산 잠긴 기간이면 위 배분 단계에서 이미 오류)
  if t.member_id is distinct from p_member_id or t.category is null then
    update public.transactions
       set member_id = p_member_id, category = coalesce(category, '회비')
     where id = p_transaction_id;
  end if;

  v_name := regexp_replace(btrim(coalesce(t.counterparty_name, '')), '\s+', ' ', 'g');
  if p_save_alias and v_name <> '' and v_name <> m.name then
    insert into public.member_aliases (member_id, alias, note, created_by)
    values (p_member_id, v_name, '입금 매칭에서 자동 저장', public.current_member_id())
    on conflict (member_id, alias) do nothing;
  end if;
end
$$;

-- ---------------------------------------------------------------------
-- 4) 현금 등 통장 밖 납부: 수입 거래를 만들고 바로 배분
-- ---------------------------------------------------------------------
create or replace function public.record_manual_payment(
  p_member_id uuid,
  p_amount bigint,
  p_occurred_at timestamptz,
  p_description text,
  p_allocations jsonb
)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  v_id uuid;
  v_name text;
begin
  if not public.is_admin() then
    raise exception '관리자만 납부를 기록할 수 있습니다.' using errcode = '42501';
  end if;
  if coalesce(p_amount, 0) <= 0 then
    raise exception '금액을 입력하세요.' using errcode = 'P0001';
  end if;
  select name into v_name from public.members where id = p_member_id and deleted_at is null;
  if v_name is null then
    raise exception '회원을 찾을 수 없습니다.' using errcode = 'P0001';
  end if;

  insert into public.transactions
    (occurred_at, direction, amount, counterparty_name, category, description, member_id, source, created_by)
  values
    (coalesce(p_occurred_at, now()), 'income', p_amount, v_name, '회비',
     coalesce(nullif(btrim(p_description), ''), '현금 납부'), p_member_id, 'manual', public.current_member_id())
  returning id into v_id;

  perform public.allocate_payment(v_id, p_member_id, p_allocations, false);
  return v_id;
end
$$;

-- ---------------------------------------------------------------------
-- 권한
-- ---------------------------------------------------------------------
revoke execute on function public.generate_dues_assessments(uuid, int, text, uuid[]) from public, anon;
revoke execute on function public.import_bank_transactions(text, text, text, jsonb) from public, anon;
revoke execute on function public.allocate_payment(uuid, uuid, jsonb, boolean) from public, anon;
revoke execute on function public.record_manual_payment(uuid, bigint, timestamptz, text, jsonb) from public, anon;
grant execute on function public.generate_dues_assessments(uuid, int, text, uuid[]) to authenticated;
grant execute on function public.import_bank_transactions(text, text, text, jsonb) to authenticated;
grant execute on function public.allocate_payment(uuid, uuid, jsonb, boolean) to authenticated;
grant execute on function public.record_manual_payment(uuid, bigint, timestamptz, text, jsonb) to authenticated;

-- 월회비 업데이트(20261220…)를 먼저 실행한 경우: 새 버전(달 선택)만 남겨 이름이 겹치지 않게 한다
do $$
begin
  if to_regprocedure('public.generate_dues_assessments(uuid, integer, text, uuid[], integer[])') is not null then
    drop function if exists public.generate_dues_assessments(uuid, int, text, uuid[]);
  end if;
end
$$;

select '회비·거래내역 기능 설치 완료' as result;
