\set ON_ERROR_STOP 0
\pset pager off
-- 준비(슈퍼유저)
insert into auth.users(id) values
 ('00000000-0000-0000-0000-00000000000a'),('00000000-0000-0000-0000-00000000000b'),
 ('00000000-0000-0000-0000-0000000000ad'),('00000000-0000-0000-0000-00000000000c');
insert into nickname_words values ('adj','반짝이는'),('adj','졸린'),('noun','고양이'),('noun','여우');
insert into banned_words values ('시발');
insert into works(id,slug,title) values ('10000000-0000-0000-0000-000000000001','novel','작품');
insert into episodes(id,work_id,number,title,is_prologue,publish_at) values
 ('20000000-0000-0000-0000-000000000000','10000000-0000-0000-0000-000000000001',0,'프롤로그',true,now()-interval '2 day'),
 ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001',1,'1화',false,now()-interval '1 day'),
 ('20000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001',2,'2화 예약',false,now()+interval '1 day');
insert into episode_bodies values ('20000000-0000-0000-0000-000000000000','프롤로그 본문'),
 ('20000000-0000-0000-0000-000000000001','1화 본문'),('20000000-0000-0000-0000-000000000002','2화 본문');

\echo '== T1 비회원: 프롤로그 본문만 보여야 함 (1행)'
set role anon; select set_config('request.jwt.claim.sub','',false);
select episode_id from episode_bodies;
\echo '== T2 비회원: 예약 회차 목록 숨김 (2행)'
select number from episodes order by 1;
reset role;

\echo '== T3 A 로그인, 가입 전: 1화 본문 안 보임 (1행)'
set role authenticated; select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
select count(*) from episode_bodies;
\echo '== T4 14세 미동의 가입 → 오류'
select complete_onboarding('독자A', false, 't1','p1', false);
\echo '== T5 특수문자/공백/비속어 닉네임 → 오류 3건'
select complete_onboarding('독자 A', true,'t1','p1',false);
select complete_onboarding('독자!', true,'t1','p1',false);
select complete_onboarding('시발놈', true,'t1','p1',false);
\echo '== T6 정상 가입'
select complete_onboarding('독자A', true,'t1','p1',true);
\echo '== T7 가입 후 본문 2행 (예약 제외)'
select count(*) from episode_bodies;
\echo '== T8 B 가입: 대소문자만 다른 중복 → 오류, 빈 값 → 랜덤'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false);
select complete_onboarding('독자a', true,'t1','p1',false);
select complete_onboarding('독자A'::text, true,'t1','p1',false);
select complete_onboarding('', true,'t1','p1',false) as random_nick;
\echo '== T9 B는 A의 프로필·동의 이력 못 봄 (0, 4=본인것만)'
select count(*) from profiles where id <> auth.uid();
select count(*) from consents;
\echo '== T10 평점: 등록 OK, 재등록·수정 실패'
insert into ratings(episode_id,user_id,score) values ('20000000-0000-0000-0000-000000000001',auth.uid(),5);
insert into ratings(episode_id,user_id,score) values ('20000000-0000-0000-0000-000000000001',auth.uid(),1);
update ratings set score=1; select score from ratings;
\echo '== T11 평균은 10개 미만이면 null'
select rating_count, rating_avg from episode_rating_stats;
\echo '== T12 A 댓글, B 답글, 답글의 답글 실패'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
insert into comments(id,episode_id,author_id,body) values ('30000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',auth.uid(),'첫 댓글');
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000b',false);
insert into comments(id,episode_id,parent_id,author_id,body) values ('30000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',auth.uid(),'답글');
insert into comments(episode_id,parent_id,author_id,body) values ('20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000002',auth.uid(),'답글의 답글');
\echo '== T13 B가 A 댓글 수정 시도 → 0행, like_count 조작 → 권한 오류'
update comments set body='해킹' where id='30000000-0000-0000-0000-000000000001';
update comments set like_count=999 where id='30000000-0000-0000-0000-000000000002';
\echo '== T14 좋아요: B가 A 댓글, A가 본인 댓글, 중복 실패, 취소'
insert into comment_likes values ('30000000-0000-0000-0000-000000000001',auth.uid());
insert into comment_likes values ('30000000-0000-0000-0000-000000000001',auth.uid());
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000a',false);
insert into comment_likes values ('30000000-0000-0000-0000-000000000001',auth.uid());
delete from comment_likes where user_id=auth.uid();
\echo '== T15 A 본인 댓글 수정 → edited_at 기록'
update comments set body='첫 댓글(수정)' where id='30000000-0000-0000-0000-000000000001';
select nickname, body, like_count, edited_at is not null as edited from comment_feed where parent_id is null;
\echo '== T16 A 삭제 → 자리 남고 본문 가림, 답글 유지'
select delete_my_comment('30000000-0000-0000-0000-000000000001');
select nickname, state, body, like_count from comment_feed order by created_at;
\echo '== T17 피드백: 최신 공개 회차(1화) OK, 프롤로그 실패, 10초 내 연속 실패'
insert into feedbacks(episode_id,user_id,body) values ('20000000-0000-0000-0000-000000000001',auth.uid(),'다음엔 이랬으면');
insert into feedbacks(episode_id,user_id,body) values ('20000000-0000-0000-0000-000000000000',auth.uid(),'프롤로그');
insert into feedbacks(episode_id,user_id,body) values ('20000000-0000-0000-0000-000000000001',auth.uid(),'또');
\echo '== T18 회원은 피드백 열람 불가 (0)'
select count(*) from feedbacks;
\echo '== T19 닉네임 변경 OK, 1주일 내 재변경 실패'
select change_nickname('독자에이');
select change_nickname('독자비');
\echo '== T20 C가 A의 옛 닉네임 사용 불가'
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-00000000000c',false);
select complete_onboarding('독자A', true,'t1','p1',false);
\echo '== T20b 사유 코드: format, banned, taken, ok'
select nickname_check('독자 A'), nickname_check('시발놈'), nickname_check('독자에이'), nickname_check('새독자');
\echo '== T21 탈퇴 함수 클라이언트 직접 호출 불가'
select prepare_withdrawal('00000000-0000-0000-0000-00000000000a');
reset role;

\echo '== T22 관리자: aal1이면 권한 없음, aal2면 피드백 열람'
insert into profiles(id,nickname,age_14_confirmed_at) values ('00000000-0000-0000-0000-0000000000ad','작가',now());
insert into admins(user_id) values ('00000000-0000-0000-0000-0000000000ad');
set role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-0000000000ad',false);
select set_config('request.jwt.claims','{"aal":"aal1"}',false);
select count(*) as aal1_feedbacks from feedbacks;
select set_config('request.jwt.claims','{"aal":"aal2"}',false);
select count(*) as aal2_feedbacks from feedbacks;
\echo '== T22b 관리자 발송 이력 조회 가능 (0행, 오류 없음)'
select count(*) from episode_notifications;
\echo '== T23 관리자 답글 → 작가 배지, 숨김 처리 + 감사 로그'
insert into comments(episode_id,parent_id,author_id,body) values ('20000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001',auth.uid(),'작가입니다');
select admin_set_comment_hidden('30000000-0000-0000-0000-000000000002', true, '스포일러');
select count(*) as audit from admin_audit_logs;
reset role;

\echo '== T24 탈퇴(A): service_role 흐름'
set role service_role;
select prepare_withdrawal('00000000-0000-0000-0000-00000000000a');
reset role;
delete from auth.users where id='00000000-0000-0000-0000-00000000000a';
select (select count(*) from profiles where id='00000000-0000-0000-0000-00000000000a') prof,
       (select count(*) from consents where user_id='00000000-0000-0000-0000-00000000000a') cons,
       (select count(*) from feedbacks where user_id is null) fb_kept,
       (select count(*) from reserved_nicknames where nickname='독자에이') reserved;
select set_config('request.jwt.claim.sub','',false); select set_config('request.jwt.claims','',false);
set role anon;
\echo '== T25 탈퇴 회원 댓글은 스냅샷 닉네임, 숨김 댓글 본문 가림, 작가 배지'
select nickname, state, body, is_admin_reply from comment_feed order by created_at;
\echo '== T26 비회원은 동의 현황 뷰 못 봄 (0)'
select count(*) from marketing_consent_current;
