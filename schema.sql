-- Secret Ballot: database setup.
-- Paste this whole file into Supabase > SQL Editor and press Run. Safe to run again.
--
-- What is stored, and what is not:
--   accounts  only a hash of each person's key. No username, no password.
--   members   who is in a group, as a random codename plus a hash of the group and
--             the person's key. The key is never stored, so a member can't be matched
--             to an account, or to the same person in another group.
--   receipts  which members have voted on a poll, so nobody votes twice and the poll
--             knows when everyone is done. Never what they chose.
--   options   a count of votes. Nothing records who chose what.

create schema if not exists ballot;

create table if not exists ballot.accounts (
  key_hash text primary key
);

create table if not exists ballot.groups (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 1 and 60),
  owner_hash text not null -- the founder's member_hash
);
create unique index if not exists groups_name_idx on ballot.groups (lower(name));

create table if not exists ballot.members (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references ballot.groups on delete cascade,
  member_hash text not null,
  codename text not null,
  joined_at timestamptz not null default now(),
  unique (group_id, member_hash),
  unique (group_id, codename)
);

create table if not exists ballot.polls (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references ballot.groups on delete cascade,
  question text not null check (char_length(question) between 1 and 200),
  author_receipt text not null, -- lets the author delete the poll without naming them
  created_at timestamptz not null default now(),
  ended boolean not null default false
);
create index if not exists polls_group_idx on ballot.polls (group_id);

create table if not exists ballot.options (
  id uuid primary key default gen_random_uuid(),
  poll_id uuid not null references ballot.polls on delete cascade,
  position int not null,
  label text not null check (char_length(label) between 1 and 100),
  votes int not null default 0
);
create index if not exists options_poll_idx on ballot.options (poll_id);

-- Deliberately has no option or time column.
create table if not exists ballot.receipts (
  poll_id uuid not null references ballot.polls on delete cascade,
  member_hash text not null,
  primary key (poll_id, member_hash)
);

-- Nothing can touch the tables directly; the public functions below are the only way in.
alter table ballot.accounts enable row level security;
alter table ballot.groups   enable row level security;
alter table ballot.members  enable row level security;
alter table ballot.polls    enable row level security;
alter table ballot.options  enable row level security;
alter table ballot.receipts enable row level security;
revoke all on schema ballot from public;
revoke all on all tables in schema ballot from public;

---------- Settings ----------

-- A poll never ends with fewer votes than this. With 1 or 2 votes, the result
-- would tell people exactly how someone else voted.
create or replace function ballot.min_votes() returns int
language sql immutable set search_path = '' as $$ select 3 $$;

-- How long a poll must have been waiting on a member before the founder can kick them.
create or replace function ballot.inactive_after() returns interval
language sql immutable set search_path = '' as $$ select interval '24 hours' $$;

---------- Internal helpers ----------

create or replace function ballot.hash(value text) returns text
language sql immutable set search_path = '' as $$
  select encode(sha256(convert_to(value, 'UTF8')), 'hex')
$$;

create or replace function ballot.require_account(member_key text) returns void
language plpgsql stable set search_path = '' as $$
begin
  if not exists (select 1 from ballot.accounts
                 where key_hash = ballot.hash('account|' || member_key)) then
    raise exception 'not_signed_in';
  end if;
end $$;

create or replace function ballot.member_hash(target_group uuid, member_key text) returns text
language sql immutable set search_path = '' as $$
  select ballot.hash('member|' || target_group || '|' || member_key)
$$;

create or replace function ballot.author_receipt(target_poll uuid, member_key text) returns text
language sql immutable set search_path = '' as $$
  select ballot.hash('author|' || target_poll || '|' || member_key)
$$;

-- Everything that can change who has voted, or who still has to, takes this lock first.
-- Without it, the last two voters could each miss the other and the poll would never end.
create or replace function ballot.lock_group(target_group uuid) returns void
language plpgsql set search_path = '' as $$
begin
  perform 1 from ballot.groups where id = target_group for update;
  if not found then raise exception 'group_not_found'; end if;
end $$;

-- Checks the account and its membership, and returns its member_hash.
create or replace function ballot.require_member(target_group uuid, member_key text) returns text
language plpgsql set search_path = '' as $$
declare
  me text := ballot.member_hash(target_group, member_key);
begin
  perform ballot.require_account(member_key);
  if not exists (select 1 from ballot.members m
                 where m.group_id = target_group and m.member_hash = me) then
    raise exception 'not_a_member';
  end if;
  return me;
end $$;

create or replace function ballot.require_founder(target_group uuid, member_key text) returns void
language plpgsql set search_path = '' as $$
begin
  perform ballot.require_account(member_key);
  if not exists (select 1 from ballot.groups g
                 where g.id = target_group
                   and g.owner_hash = ballot.member_hash(target_group, member_key)) then
    raise exception 'not_the_founder';
  end if;
end $$;

create or replace function ballot.add_member(target_group uuid, member_key text) returns void
language plpgsql set search_path = '' as $$
declare
  colours text[] := '{Amber,Azure,Bronze,Coral,Crimson,Copper,Golden,Indigo,Ivory,Jade,Lilac,Maroon,Mint,Olive,Pearl,Plum,Ruby,Rusty,Scarlet,Silver,Teal,Violet}';
  animals text[] := '{Badger,Bison,Crane,Falcon,Ferret,Gecko,Heron,Ibex,Koala,Lemur,Lynx,Magpie,Marten,Moose,Newt,Otter,Panda,Puffin,Raven,Seal,Stoat,Tapir,Toad,Walrus,Wombat,Yak}';
  name text;
  tries int := 0;
begin
  loop
    name := colours[1 + floor(random() * cardinality(colours))::int] || ' '
         || animals[1 + floor(random() * cardinality(animals))::int];
    if tries > 20 then name := name || ' ' || floor(random() * 1000000)::int; end if;
    exit when not exists (select 1 from ballot.members m
                          where m.group_id = target_group and m.codename = name);
    tries := tries + 1;
  end loop;
  insert into ballot.members (group_id, member_hash, codename)
    values (target_group, ballot.member_hash(target_group, member_key), name)
    on conflict (group_id, member_hash) do nothing;
end $$;

-- Ends every poll in the group that is no longer waiting on any current member.
create or replace function ballot.end_finished_polls(target_group uuid) returns void
language sql set search_path = '' as $$
  update ballot.polls p set ended = true
  where p.group_id = target_group and not p.ended
    and (select count(*) from ballot.receipts r where r.poll_id = p.id) >= ballot.min_votes()
    and not exists (
      select 1 from ballot.members m
      where m.group_id = target_group
        and not exists (select 1 from ballot.receipts r
                        where r.poll_id = p.id and r.member_hash = m.member_hash))
$$;

-- Open polls still waiting on each member, and since when.
create or replace view ballot.waiting as
  select m.id as member_id, m.group_id, m.member_hash,
         count(p.id) as polls,
         -- greatest() skips nulls, so without the filter this would be joined_at when up to date
         min(greatest(p.created_at, m.joined_at)) filter (where p.id is not null) as since
  from ballot.members m
  left join ballot.polls p
    on p.group_id = m.group_id and not p.ended
   and not exists (select 1 from ballot.receipts r
                   where r.poll_id = p.id and r.member_hash = m.member_hash)
  group by m.id;
revoke all on ballot.waiting from public;

---------- Accounts ----------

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
  perform ballot.require_account(member_key);
end $$;

---------- Groups ----------

create or replace function public.list_groups(member_key text) returns json
language plpgsql security definer set search_path = '' as $$
begin
  perform ballot.require_account(member_key);
  return (
    select coalesce(json_agg(json_build_object(
      'id', g.id,
      'name', g.name,
      'members', (select count(*) from ballot.members m where m.group_id = g.id),
      'joined', w.member_id is not null,
      'waiting', coalesce(w.polls, 0)
    ) order by w.member_id is null, lower(g.name)), '[]'::json)
    from ballot.groups g
    left join ballot.waiting w
      on w.group_id = g.id and w.member_hash = ballot.member_hash(g.id, member_key)
  );
end $$;

create or replace function public.create_group(member_key text, group_name text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  new_id uuid := gen_random_uuid();
begin
  perform ballot.require_account(member_key);
  insert into ballot.groups (id, name, owner_hash)
    values (new_id, trim(group_name), ballot.member_hash(new_id, member_key));
  perform ballot.add_member(new_id, member_key);
  return new_id;
exception when unique_violation then
  raise exception 'group_name_taken';
end $$;

create or replace function public.join_group(member_key text, target_group uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform ballot.require_account(member_key);
  perform ballot.lock_group(target_group);
  perform ballot.add_member(target_group, member_key);
end $$;

create or replace function public.leave_group(member_key text, target_group uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  me text;
begin
  perform ballot.lock_group(target_group);
  me := ballot.require_member(target_group, member_key);
  if exists (select 1 from ballot.groups g where g.id = target_group and g.owner_hash = me) then
    raise exception 'founder_cannot_leave';
  end if;
  delete from ballot.members m where m.group_id = target_group and m.member_hash = me;
  perform ballot.end_finished_polls(target_group);
end $$;

create or replace function public.delete_group(member_key text, target_group uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform ballot.lock_group(target_group);
  perform ballot.require_founder(target_group, member_key);
  delete from ballot.groups g where g.id = target_group;
end $$;

create or replace function public.kick_member(member_key text, target_group uuid, target_member uuid)
returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform ballot.lock_group(target_group);
  perform ballot.require_founder(target_group, member_key);
  delete from ballot.members m
    using ballot.waiting w, ballot.groups g
    where m.id = target_member and m.group_id = target_group
      and g.id = target_group and m.member_hash <> g.owner_hash
      and w.member_id = m.id and w.since <= now() - ballot.inactive_after();
  if not found then raise exception 'not_inactive'; end if;
  perform ballot.end_finished_polls(target_group);
end $$;

-- People who haven't joined get only the name and size. Counts per option are only sent
-- once a poll has ended. The member list is only sent to the founder.
create or replace function public.get_group(member_key text, target_group uuid) returns json
language plpgsql security definer set search_path = '' as $$
declare
  g ballot.groups;
  me ballot.members;
  size int;
begin
  perform ballot.require_account(member_key);
  select * into g from ballot.groups where id = target_group;
  if not found then raise exception 'group_not_found'; end if;
  select count(*) into size from ballot.members m where m.group_id = g.id;
  select * into me from ballot.members m
    where m.group_id = g.id and m.member_hash = ballot.member_hash(g.id, member_key);
  if not found then
    return json_build_object('id', g.id, 'name', g.name, 'members', size, 'joined', false);
  end if;

  return json_build_object(
    'id', g.id, 'name', g.name, 'members', size, 'joined', true,
    'codename', me.codename,
    'founder', g.owner_hash = me.member_hash,
    'min_votes', ballot.min_votes(),
    'inactive_hours', extract(epoch from ballot.inactive_after()) / 3600,
    'roster', case when g.owner_hash = me.member_hash then (
      select json_agg(json_build_object(
        'id', m.id,
        'codename', m.codename,
        'me', m.id = me.id,
        'waiting', w.polls,
        'waiting_hours', floor(extract(epoch from now() - w.since) / 3600),
        'inactive', m.id <> me.id and coalesce(w.since <= now() - ballot.inactive_after(), false)
      ) order by m.codename)
      from ballot.members m join ballot.waiting w on w.member_id = m.id
      where m.group_id = g.id) end,
    'polls', (
      select coalesce(json_agg(json_build_object(
        'id', p.id,
        'question', p.question,
        'mine', p.author_receipt = ballot.author_receipt(p.id, member_key),
        'ended', p.ended,
        'voted', exists (select 1 from ballot.receipts r
                         where r.poll_id = p.id and r.member_hash = me.member_hash),
        'votes', (select count(*) from ballot.receipts r where r.poll_id = p.id),
        'waiting_on', (select count(*) from ballot.members m
                       where m.group_id = g.id and not exists (
                         select 1 from ballot.receipts r
                         where r.poll_id = p.id and r.member_hash = m.member_hash)),
        'options', (
          select json_agg(json_build_object(
            'id', o.id, 'label', o.label,
            'votes', case when p.ended then o.votes end) order by o.position)
          from ballot.options o where o.poll_id = p.id)
      ) order by p.ended, p.created_at desc), '[]'::json)
      from ballot.polls p where p.group_id = g.id)
  );
end $$;

---------- Polls ----------

create or replace function public.create_poll(
  member_key text, target_group uuid, question text, options text[]) returns void
language plpgsql security definer set search_path = '' as $$
declare
  new_id uuid := gen_random_uuid();
  labels text[];
begin
  perform ballot.require_member(target_group, member_key);
  select array_agg(trim(l) order by n) into labels
    from unnest(options) with ordinality as t(l, n) where trim(l) <> '';
  if coalesce(cardinality(labels), 0) not between 2 and 10 then
    raise exception 'need_2_to_10_options';
  end if;
  if (select count(distinct lower(l)) from unnest(labels) l) < cardinality(labels) then
    raise exception 'duplicate_options';
  end if;
  insert into ballot.polls (id, group_id, question, author_receipt)
    values (new_id, target_group, trim(create_poll.question),
            ballot.author_receipt(new_id, member_key));
  insert into ballot.options (poll_id, position, label)
    select new_id, n, l from unnest(labels) with ordinality as t(l, n);
end $$;

create or replace function public.cast_vote(member_key text, target_option uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  poll ballot.polls;
  me text;
begin
  perform ballot.require_account(member_key);
  select p.* into poll from ballot.options o join ballot.polls p on p.id = o.poll_id
    where o.id = target_option;
  if not found then raise exception 'poll_not_found'; end if;
  perform ballot.lock_group(poll.group_id);
  me := ballot.require_member(poll.group_id, member_key);

  select p.* into poll from ballot.polls p where p.id = poll.id; -- fresh, now it's locked
  if not found then raise exception 'poll_not_found'; end if;
  if exists (select 1 from ballot.receipts r
             where r.poll_id = poll.id and r.member_hash = me) then
    raise exception 'already_voted';
  end if;
  if poll.ended then raise exception 'poll_ended'; end if;

  insert into ballot.receipts values (poll.id, me);
  -- Rewrites every option, not just the chosen one. Otherwise Postgres's internal
  -- row versions would show the database owner which option changed with this receipt.
  update ballot.options o set votes = o.votes + (o.id = target_option)::int
    where o.poll_id = poll.id;
  perform ballot.end_finished_polls(poll.group_id);
end $$;

create or replace function public.delete_poll(member_key text, target_poll uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform ballot.require_account(member_key);
  delete from ballot.polls p
    where p.id = target_poll
      and p.author_receipt = ballot.author_receipt(p.id, member_key);
  if not found then raise exception 'poll_not_found'; end if;
end $$;

---------- Who may call what ----------

revoke execute on all functions in schema ballot from public;
do $$
declare
  f text;
begin
  foreach f in array array[
    'sign_up(text)', 'log_in(text)', 'list_groups(text)', 'create_group(text, text)',
    'join_group(text, uuid)', 'leave_group(text, uuid)', 'delete_group(text, uuid)',
    'kick_member(text, uuid, uuid)', 'get_group(text, uuid)',
    'create_poll(text, uuid, text, text[])', 'cast_vote(text, uuid)', 'delete_poll(text, uuid)']
  loop
    execute 'revoke execute on function public.' || f || ' from public';
    execute 'grant execute on function public.' || f || ' to anon';
  end loop;
end $$;

notify pgrst, 'reload schema';
