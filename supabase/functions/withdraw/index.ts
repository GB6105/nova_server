// 회원 탈퇴 (화면 5-E). POST만 받는다.
// 순서: 호출한 회원 확인 → prepare_withdrawal(닉네임 예약·댓글 닉네임 스냅샷) → auth 사용자 삭제.
// 사용자 삭제 뒤 profiles가 cascade로 지워지고, 댓글·평점·피드백은 author_id/user_id만 null이 된다(20261130000000_init.sql).
// 인증·환경 변수 근거: https://supabase.com/docs/guides/functions/auth
//   https://supabase.com/docs/guides/functions/auth-headers · https://supabase.com/docs/guides/functions/secrets
// 비밀값은 코드에 두지 않는다. SUPABASE_URL·SUPABASE_SECRET_KEYS·SUPABASE_JWKS는 실행 환경이 넣어 준다.
import { createSupabaseContext } from 'npm:@supabase/server@1'

// 브라우저에서 직접 호출할 때만 쓴다(웹은 Next.js 서버에서 호출). ALLOWED_ORIGINS=쉼표로 구분한 출처 목록.
// 값이 없거나 요청 출처가 목록에 없으면 CORS 헤더를 주지 않는다.
const allowedOrigins = (Deno.env.get('ALLOWED_ORIGINS') ?? '')
  .split(',').map((s) => s.trim()).filter(Boolean)

function corsHeaders(req: Request): Record<string, string> {
  const origin = req.headers.get('origin')
  if (!origin || !allowedOrigins.includes(origin)) return {}
  return {
    'Access-Control-Allow-Origin': origin,
    'Vary': 'Origin',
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

    const { data: ctx, error } = await createSupabaseContext(req, { auth: 'user' })
    const uid = ctx?.userClaims?.id
    if (error || !uid) {
      console.error('withdraw: auth failed', error?.code ?? 'no_user_id')
      return reply(req, { error: 'unauthorized' }, 401)
    }

    // 이미 탈퇴한 회원의 토큰은 만료 전까지 서명이 유효하므로 사용자가 실제로 있는지 확인한다
    const admin = ctx.supabaseAdmin
    const found = await admin.auth.admin.getUserById(uid)
    if (found.error || !found.data.user) {
      if (found.error && found.error.status !== 404) {
        console.error('withdraw: lookup failed', found.error.code)
        return reply(req, { error: 'lookup_failed' }, 500)
      }
      return reply(req, { error: 'unauthorized' }, 401)
    }

    // 재시도해도 같은 결과가 되도록 prepare_withdrawal은 닉네임 예약을 on conflict do nothing으로 처리한다
    const prep = await admin.rpc('prepare_withdrawal', { p_user: uid })
    if (prep.error) {
      console.error('withdraw: prepare failed', prep.error.code)
      return reply(req, { error: 'prepare_failed' }, 500)
    }
    const del = await admin.auth.admin.deleteUser(uid)
    if (del.error) {
      console.error('withdraw: delete failed', del.error.code)
      return reply(req, { error: 'delete_failed' }, 500)
    }
    return reply(req, { ok: true }, 200)
  },
}
