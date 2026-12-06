// 회원 탈퇴 (화면 5-E). POST만 받는다.
// 순서: 호출한 회원 확인 → (관리자 조건 확인) → auth 사용자 삭제. 마지막 관리자 보호의 최종 판단은 DB 트리거가 한다.
// 닉네임 예약과 댓글 닉네임 스냅샷은 profiles BEFORE DELETE 트리거가 삭제와 같은 트랜잭션에서 처리한다
// (20261130000800). 삭제 뒤 profiles가 cascade로 지워지고, 댓글·평점·피드백은 author_id/user_id만 null이 된다.
// 인증·환경 변수 근거: https://supabase.com/docs/guides/functions/auth
//   https://supabase.com/docs/guides/functions/auth-headers · https://supabase.com/docs/guides/functions/secrets
// 비밀값은 코드에 두지 않는다. SUPABASE_URL·SUPABASE_SECRET_KEYS·SUPABASE_JWKS는 실행 환경이 넣어 준다.
import { createSupabaseContext } from 'npm:@supabase/server@1.9.2'

// 토큰의 iss는 Supabase Auth 주소다. 호스팅 환경에서는 SUPABASE_URL과 같지만 로컬 CLI는 컨테이너 내부 주소
// (http://kong:8000)라 달라서, 로컬 검증용으로만 AUTH_JWT_ISSUER로 덮어쓸 수 있게 한다. 운영에서는 설정하지 않는다.
// 빈 값은 설정하지 않은 것으로 보고, 주소 끝의 '/'는 지워 '//auth/v1'이 되지 않게 한다(잘못되면 모든 요청이 401).
const issuerOverride = Deno.env.get('AUTH_JWT_ISSUER')?.trim()
const issuer = issuerOverride
  ? issuerOverride
  : `${(Deno.env.get('SUPABASE_URL') ?? '').replace(/\/+$/, '')}/auth/v1`

// 브라우저에서 직접 호출할 때만 쓴다(웹은 Next.js 서버에서 호출). ALLOWED_ORIGINS=쉼표로 구분한 출처 목록.
// 값이 없거나 요청 출처가 목록에 없으면 CORS 허용 헤더를 주지 않는다.
const allowedOrigins = (Deno.env.get('ALLOWED_ORIGINS') ?? '')
  .split(',').map((s) => s.trim()).filter(Boolean)

function corsHeaders(req: Request): Record<string, string> {
  const origin = req.headers.get('origin')
  // 출처에 따라 응답이 달라지므로 허용 여부와 상관없이 Vary를 붙인다(공유 캐시 오염 방지)
  const base: Record<string, string> = { Vary: 'Origin' }
  if (!origin || !allowedOrigins.includes(origin)) return base
  return {
    ...base,
    'Access-Control-Allow-Origin': origin,
    // supabase-js가 보내는 헤더 (https://supabase.com/docs/guides/functions/cors)
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Access-Control-Max-Age': '600',
  }
}

// 응답과 로그에는 짧은 코드만 쓴다(이메일·토큰·사용자 ID 금지)
function reply(req: Request, body: Record<string, unknown>, status: number): Response {
  return Response.json(body, { status, headers: corsHeaders(req) })
}

export default {
  async fetch(req: Request): Promise<Response> {
    if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: corsHeaders(req) })
    if (req.method !== 'POST') {
      return new Response(JSON.stringify({ error: 'method_not_allowed' }), {
        status: 405,
        headers: { ...corsHeaders(req), Allow: 'POST, OPTIONS', 'Content-Type': 'application/json' },
      })
    }

    // 플랫폼의 verify_jwt는 publishable 키도 통과시키므로 여기서 사용자 JWT를 직접 검증한다
    const { data: ctx, error } = await createSupabaseContext(req, {
      auth: 'user', audience: 'authenticated', issuer,
    })
    if (error) {
      // 서명 키 조회 실패 같은 서버 쪽 문제(5xx)는 호출자 잘못이 아니므로 401로 돌려보내지 않는다
      if (error.status >= 500) {
        console.error('withdraw: auth unavailable', error.code)
        return reply(req, { error: 'auth_unavailable' }, 500)
      }
      console.error('withdraw: auth failed', error.code)
      return reply(req, { error: 'unauthorized' }, 401)
    }
    const uid = ctx.userClaims?.id
    if (!uid) return reply(req, { error: 'unauthorized' }, 401)

    // 이미 탈퇴한 회원의 토큰은 만료 전까지 서명이 유효하다
    const admin = ctx.supabaseAdmin
    const found = await admin.auth.admin.getUserById(uid)
    if (found.error || !found.data.user) {
      if (found.error && found.error.status !== 404) {
        console.error('withdraw: lookup failed', found.error.code)
        return reply(req, { error: 'lookup_failed' }, 500)
      }
      return reply(req, { error: 'already_withdrawn' }, 410)
    }

    // 관리자는 MFA(aal2) 세션에서만 탈퇴할 수 있고, 마지막 관리자는 탈퇴할 수 없다
    const admins = await admin.from('admins').select('user_id')
    if (admins.error) {
      console.error('withdraw: admins lookup failed', admins.error.code)
      return reply(req, { error: 'lookup_failed' }, 500)
    }
    if (admins.data.some((a: { user_id: string }) => a.user_id === uid)) {
      if (ctx.jwtClaims?.aal !== 'aal2') return reply(req, { error: 'mfa_required' }, 403)
      if (admins.data.length <= 1) return reply(req, { error: 'last_admin' }, 409)
    }

    const del = await admin.auth.admin.deleteUser(uid)
    if (del.error) {
      // 위 사전 검사 뒤에 다른 관리자가 먼저 탈퇴하면 DB의 admins DELETE 트리거(20261130001400)가 삭제를 거부한다.
      // GoTrue는 DB 오류 문구를 그대로 주지 않을 수 있어, 실패한 뒤 상태를 다시 읽어 마지막 관리자인지 판정한다.
      const after = await admin.from('admins').select('user_id')
      if (!after.error && after.data.some((a: { user_id: string }) => a.user_id === uid) && after.data.length <= 1) {
        return reply(req, { error: 'last_admin' }, 409)
      }
      console.error('withdraw: delete failed', del.error.code)
      return reply(req, { error: 'delete_failed' }, 500)
    }
    return reply(req, { ok: true }, 200)
  },
}
