# Secret Ballot

A small voting site for friends. Anyone with an account can post polls and vote, and nobody can
see who did either. It's plain HTML/CSS/JS on GitHub Pages, with a free Supabase database.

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

## How the anonymity works

- **Usernames never leave your browser.** Your username and password are turned into a key on
  your device. The database stores only a hash of that key.
- **Votes have no voter.** Voting adds 1 to an option's count. No row says who chose what.
- **You still can't vote twice.** Each vote leaves a receipt: a hash of the poll plus your key.
  It shows that someone has voted on that poll, but not who they are or what they picked.
- **Polls have no author.** A similar hash lets you delete your own poll.

## What it can't do

- **Recover a login.** There's no email or username on file, so a forgotten password is gone.
- **Change a vote.** Nothing records which one is yours.
- **Stop someone making two accounts.** Anonymous sign-up means a friend could register twice and
  vote twice. Anyone with the link can join, too.
- **Hide what the numbers give away.** If everyone picks the same option, or you watch the count
  move as a friend says "just voted", you can work it out.
- **Hide IP addresses from the host.** Like any website, GitHub and Supabase see visitors' IP
  addresses, and the Supabase project's owner may see them in its logs. They aren't saved with votes.

Free Supabase projects pause after about a week without use. If the site stops responding, open
the Supabase dashboard and resume the project.
