# Secret Ballot

A small voting site for friends. Anyone with an account can start or join a group, post polls in
it and vote, and nobody can see who posted or chose what. It's plain HTML/CSS/JS on GitHub Pages, with a free Supabase database.

## Set it up (about 10 minutes)

**1. Make the database**

1. Create a free project at [supabase.com](https://supabase.com).
2. Open **SQL Editor**, paste in all of [`schema.sql`](schema.sql), and press **Run**.
3. In the project's settings, find the **Project URL** and the **publishable** key
   (the older **anon** key also works).

**2. Connect the site**

Put those two values in [`config.js`](config.js) and commit. Both are meant to be public.
Never use the `secret` or `service_role` key here.

**3. Publish it**

In this repository on GitHub: **Settings > Pages > Deploy from a branch**, choose `main` and
`/ (root)`, then save. After a minute or so your site is at
`https://YOUR-NAME.github.io/REPO-NAME/`. Send that link to your friends.

(On a free GitHub plan, the repository must be public to use Pages.)

To run it on your own computer, use `python3 -m http.server` in this folder and open
<http://localhost:8000>.

## How groups work

- Every group is public: anyone with an account can find it and join. To invite friends, send them
  the address of the group's page.
- A poll ends, and its results appear, once **everyone in the group** has voted. Until then nobody
  sees the counts. People who join while a poll is open need to vote on it too.
- A poll also needs **at least 3 votes** to end. With one or two, the result would show how
  someone voted. In a group of two, polls stay open until a third person joins and votes.
- The **founder** can kick members who have kept an open poll waiting for 24 hours or more. The
  poll stops waiting for them, and they can join again. Founders can also delete the group.
- Votes still count after someone leaves or is kicked.

To change the 3-vote or 24-hour rule, edit `min_votes` or `inactive_after` in `schema.sql` and run
the file again.

## How the anonymity works

- **Usernames never leave your browser.** Your username and password are turned into a key on
  your device. The database stores only a hash of that key.
- **Votes have no voter.** Voting adds 1 to an option's count. No row says who chose what.
- **Founders see codenames.** Each member gets a random name like "Teal Otter", different in every
  group. The founder sees which codenames still have to vote, never what anyone chose.
- **You still can't vote twice.** The database keeps which members have voted on a poll, under a
  hash that can't be matched to an account.
- **Polls have no author.** A similar hash lets you delete your own poll.

## What it can't do

- **Recover a login.** There's no email or username on file, so a forgotten password is gone.
  If that was the founder's, the group has no founder any more.
- **Change a vote.** Nothing records which one is yours.
- **Stop someone making two accounts.** Anonymous sign-up means a friend could join twice and vote
  twice. In a tiny group, that could also let them work out the remaining votes.
- **Hide what the situation gives away.** If everyone picks the same option, you know how they all
  voted. If a friend says "just joined" as a codename appears, the founder can link the two.
- **Hide IP addresses from the host.** Like any website, GitHub and Supabase see visitors' IP
  addresses, and the Supabase project's owner may see them in its logs. They aren't saved with votes.

Free Supabase projects pause after about a week without use. If the site stops responding, open
the Supabase dashboard and resume the project.
