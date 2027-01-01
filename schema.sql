-- Secret Ballot: database setup.
-- Paste this whole file into Supabase > SQL Editor and press Run. Safe to run again.
--
-- What is stored, and what is not:
--   accounts  only a hash of the member's key. No username, no password.
--   options   a running count of votes. No record of who chose what.
--   receipts  proof that *someone* voted on a poll, so nobody votes twice.
--             It is a hash of the poll and the member's key, and the key is never
--             stored, so a receipt can't be matched to a row in accounts.

create schema if not exists ballot;

create table if not exists ballot.accounts (
  key_hash text primary key
);

create table if not exists ballot.polls (
  id uuid primary key default gen_random_uuid(),
  seq bigint generated always as identity,
  question text not null check (char_length(question) between 1 and 200),
  owner_receipt text not null -- lets the creator delete the poll without naming them
);

create table if not exists ballot.options (
  id uuid primary key default gen_random_uuid(),
  poll_id uuid not null references ballot.polls on delete cascade,
  position int not null,
  label text not null check (char_length(label) between 1 and 100),
  votes int not null default 0
);
create index if not exists options_poll_idx on ballot.options (poll_id);

-- Deliberately has no option, account or time column.
create table if not exists ballot.receipts (
  poll_id uuid not null references ballot.polls on delete cascade,
  receipt text not null,
  primary key (poll_id, receipt)
);

-- Nothing can touch the tables directly; the functions below are the only way in.
alter table ballot.accounts enable row level security;
alter table ballot.polls    enable row level security;
alter table ballot.options  enable row level security;
alter table ballot.receipts enable row level security;
revoke all on schema ballot from public;
revoke all on all tables in schema ballot from public;

create or replace function ballot.hash(value text) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(value, 'UTF8')), 'hex')
$$;

create or replace function ballot.require_member(member_key text) returns void
language plpgsql stable set search_path = '' as $$
begin
  if not exists (select 1 from ballot.accounts
                 where key_hash = ballot.hash('account|' || member_key)) then
    raise exception 'not_signed_in';
  end if;
end $$;

create or replace function public.sign_up(member_key text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if member_key is null or member_key !~ '^[0-9a-f]{64}$' then
    raise exception 'bad_key';
  end if;
  insert into ballot.accounts values (ballot.hash('account|' || member_key))
  on conflict do nothing;
  if not found then raise exception 'account_exists'; end if;
end $$;

create or replace function public.log_in(member_key text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform ballot.require_member(member_key);
end $$;

-- Counts per option are only sent to members who have already voted on that poll.
create or replace function public.list_polls(member_key text) returns json
language plpgsql security definer set search_path = '' as $$
begin
  perform ballot.require_member(member_key);
  return (
    select coalesce(json_agg(json_build_object(
      'id', p.id,
      'question', p.question,
      'mine', p.owner_receipt = ballot.hash('owner|' || p.id || '|' || member_key),
      'voted', v.voted,
      'total', (select sum(o.votes) from ballot.options o where o.poll_id = p.id),
      'options', (
        select json_agg(json_build_object(
          'id', o.id, 'label', o.label,
          'votes', case when v.voted then o.votes end) order by o.position)
        from ballot.options o where o.poll_id = p.id)
    ) order by p.seq desc), '[]'::json)
    from ballot.polls p
    cross join lateral (
      select exists (
        select 1 from ballot.receipts r
        where r.poll_id = p.id
          and r.receipt = ballot.hash('vote|' || p.id || '|' || member_key)
      ) as voted
    ) v
  );
end $$;

create or replace function public.create_poll(member_key text, question text, options text[])
returns void
language plpgsql security definer set search_path = '' as $$
declare
  new_id uuid := gen_random_uuid();
  labels text[];
begin
  perform ballot.require_member(member_key);
  select array_agg(trim(l) order by n) into labels
    from unnest(options) with ordinality as t(l, n) where trim(l) <> '';
  if coalesce(cardinality(labels), 0) not between 2 and 10 then
    raise exception 'need_2_to_10_options';
  end if;
  if (select count(distinct lower(l)) from unnest(labels) l) < cardinality(labels) then
    raise exception 'duplicate_options';
  end if;
  insert into ballot.polls (id, question, owner_receipt)
    values (new_id, trim(create_poll.question),
            ballot.hash('owner|' || new_id || '|' || member_key));
  insert into ballot.options (poll_id, position, label)
    select new_id, n, l from unnest(labels) with ordinality as t(l, n);
end $$;

create or replace function public.cast_vote(member_key text, option_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  target uuid;
begin
  perform ballot.require_member(member_key);
  select o.poll_id into target from ballot.options o where o.id = option_id;
  if target is null then raise exception 'poll_not_found'; end if;
  insert into ballot.receipts
    values (target, ballot.hash('vote|' || target || '|' || member_key))
    on conflict do nothing;
  if not found then raise exception 'already_voted'; end if;
  update ballot.options o set votes = o.votes + 1 where o.id = option_id;
end $$;

create or replace function public.delete_poll(member_key text, poll_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform ballot.require_member(member_key);
  delete from ballot.polls p
    where p.id = delete_poll.poll_id
      and p.owner_receipt = ballot.hash('owner|' || p.id || '|' || member_key);
  if not found then raise exception 'poll_not_found'; end if;
end $$;

revoke execute on all functions in schema ballot from public;
revoke execute on function
  public.sign_up(text), public.log_in(text), public.list_polls(text),
  public.create_poll(text, text, text[]), public.cast_vote(text, uuid),
  public.delete_poll(text, uuid)
from public;
grant execute on function
  public.sign_up(text), public.log_in(text), public.list_polls(text),
  public.create_poll(text, text, text[]), public.cast_vote(text, uuid),
  public.delete_poll(text, uuid)
to anon;

notify pgrst, 'reload schema';
