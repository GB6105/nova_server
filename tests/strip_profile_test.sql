\echo '== T27 카카오 프로필 삭제: 가입·재로그인 모두 닉네임·사진·이름 제거, 식별 키·이메일 유지'
insert into auth.users(id, email, raw_user_meta_data) values ('00000000-0000-0000-0000-0000000000ee','a@kakao.com',
 '{"iss":"https://kauth.kakao.com","sub":"123","provider_id":"123","email":"a@kakao.com","email_verified":true,"name":"홍길동","full_name":"홍길동","nickname":"길동","avatar_url":"http://x","picture":"http://x","preferred_username":"길동","user_name":"길동"}');
insert into auth.identities(user_id, provider, identity_data) values ('00000000-0000-0000-0000-0000000000ee','kakao',
 '{"sub":"123","name":"홍길동","nickname":"길동","avatar_url":"http://x","email":"a@kakao.com"}');
update auth.users set raw_user_meta_data = raw_user_meta_data || '{"nickname":"다시","avatar_url":"y"}' where id='00000000-0000-0000-0000-0000000000ee';
update auth.identities set identity_data = identity_data || '{"name":"홍길동"}' where user_id='00000000-0000-0000-0000-0000000000ee';
select raw_user_meta_data from auth.users where id='00000000-0000-0000-0000-0000000000ee';
select identity_data from auth.identities where user_id='00000000-0000-0000-0000-0000000000ee';
\echo '== T28 이메일 없는 계정도 그대로 가입'
insert into auth.users(id, raw_user_meta_data) values ('00000000-0000-0000-0000-0000000000ef','{"sub":"456","nickname":"익명"}');
select email, raw_user_meta_data from auth.users where id='00000000-0000-0000-0000-0000000000ef';
