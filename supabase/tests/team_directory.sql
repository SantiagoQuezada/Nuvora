begin;
insert into auth.users(id,email,email_confirmed_at) values ('00000000-aced-4000-8000-000000000001','owner@example.invalid',now()),('00000000-aced-4000-8000-000000000002','driver@example.invalid',now());
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-aced-4000-8000-000000000001',true);
do $$
declare shop uuid; driver uuid := '00000000-aced-4000-8000-000000000002';
begin
 shop := public.create_laundry('Prueba Usuarios','DOP');
 perform public.save_staff(shop,null,'driver@example.invalid','Repartidor','courier',true);
 if (select count(*) from public.team_directory(shop))<>2 then raise exception 'directory'; end if;
 perform public.save_staff(shop,driver,null,'Repartidor','courier',false);
 perform set_config('request.jwt.claim.sub',driver::text,true);
 if public.my_role(shop) is not null or exists(select 1 from public.team_directory(shop)) then raise exception 'inactive access'; end if;
end $$;
rollback;
