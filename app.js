"use strict";

const config = window.BALLOT_CONFIG || {};
const $ = (id) => document.getElementById(id);
const MAX_OPTIONS = 10;
const STORE = "secret-ballot";

const ERRORS = {
  account_exists: "That account already exists. Log in instead.",
  not_signed_in: "That username and password don't match an account.",
  group_not_found: "That group no longer exists.",
  group_name_taken: "There's already a group with that name. Try another.",
  not_a_member: "You're not in this group any more. You can join again.",
  founder_cannot_leave: "Founders can't leave their own group, only delete it.",
  not_the_founder: "Only the founder can do that.",
  not_inactive: "That member has voted or left since you opened this page.",
  already_voted: "You've already voted on this poll.",
  poll_ended: "This poll has already ended.",
  poll_not_found: "That poll no longer exists.",
  need_2_to_10_options: "A poll needs between 2 and 10 options.",
  duplicate_options: "Two of the options are the same.",
};

// The page was out of date, so reload what's on screen as well as showing the message.
const STALE = ["group_not_found", "not_a_member", "not_inactive", "already_voted", "poll_ended", "poll_not_found"];

let session = null; // { username, key }
let signingUp = false;
let shownGroup = null; // id of the group whose content is on screen

/* ---------- Account key ----------
   The username and password are turned into a key here, in the browser.
   Only the key is ever sent, so the server never learns the username. */
async function deriveKey(username, password) {
  const bytes = (text) => new TextEncoder().encode(text.normalize("NFKC"));
  const base = await crypto.subtle.importKey("raw", bytes(password), "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits({
    name: "PBKDF2", hash: "SHA-256", iterations: 600000,
    salt: bytes("secret-ballot|" + username.trim().toLowerCase()),
  }, base, 256);
  return [...new Uint8Array(bits)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/* ---------- Server ---------- */
async function call(name, args, key = session.key) {
  let response;
  try {
    response = await fetch(`${config.url.replace(/\/+$/, "")}/rest/v1/rpc/${name}`, {
      method: "POST",
      headers: { "Content-Type": "application/json", apikey: config.key },
      body: JSON.stringify({ member_key: key, ...args }),
    });
  } catch {
    throw new Error("Couldn't reach the server. Check your connection and try again.");
  }
  const text = await response.text();
  let data = null;
  try { data = text ? JSON.parse(text) : null; } catch { /* not JSON */ }
  if (!response.ok) {
    const code = data && data.message;
    const error = new Error(ERRORS[code] || "Something went wrong on the server. Try again in a moment.");
    error.code = code;
    console.error(name, response.status, data);
    throw error;
  }
  return data;
}

/* ---------- Helpers ---------- */
function say(text) {
  $("message").textContent = text || "";
  $("message").hidden = !text;
  if (text) $("message").scrollIntoView({ block: "nearest" });
}

// Poll text comes from other people, so it is only ever set as text, never HTML.
function el(tag, props = {}, ...children) {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
}

// Runs an action with its button disabled, and shows any error.
async function run(button, action) {
  say("");
  button.disabled = true;
  try {
    await action();
  } catch (error) {
    if (error.code === "not_signed_in" && session) {
      logOut();
      say("You've been logged out. Log in again.");
    } else {
      if (STALE.includes(error.code)) await loadView().catch(() => {});
      say(error.message);
    }
  } finally {
    button.disabled = false;
  }
}

/* ---------- Logging in and out ---------- */
function showAuth(signUp) {
  signingUp = signUp;
  const label = signUp ? "Create account" : "Log in";
  $("auth-title").textContent = $("auth-submit").textContent = label;
  $("auth-switch").textContent = signUp ? "Have an account? Log in" : "New here? Create an account";
  $("signup-note").hidden = !signUp;
  $("auth-form").password.autocomplete = signUp ? "new-password" : "current-password";
}

function render() {
  $("auth").hidden = Boolean(session);
  $("account").hidden = !session;
  if (!session) $("home").hidden = $("group").hidden = true;
  $("me").textContent = session ? session.username : "";
}

function logOut() {
  session = null;
  localStorage.removeItem(STORE);
  shownGroup = null;
  for (const id of ["groups", "polls", "roster"]) $(id).replaceChildren();
  resetPollForm();
  showAuth(false);
  render();
}

$("auth-switch").onclick = () => { say(""); showAuth(!signingUp); };
$("logout").onclick = () => { say(""); logOut(); };

$("auth-form").onsubmit = (event) => {
  event.preventDefault();
  const form = event.target;
  run($("auth-submit"), async () => {
    const username = form.username.value.trim();
    if (!username) throw new Error("Enter a username.");
    const key = await deriveKey(username, form.password.value);
    await call(signingUp ? "sign_up" : "log_in", {}, key);
    session = { username, key };
    localStorage.setItem(STORE, JSON.stringify(session));
    form.reset();
    render();
    await loadView();
  });
};

/* ---------- Which page ----------
   #group-<id> in the address is a group, so its link can be shared. Anything else is the list. */
const groupInUrl = () => (/^#group-([0-9a-f-]{36})$/.exec(location.hash) || [])[1] || null;

async function loadView() {
  const id = groupInUrl();
  if (!id) return showHome(await call("list_groups"));
  try {
    const group = await call("get_group", { target_group: id });
    if (session && groupInUrl() === id) showGroup(group);
  } catch (error) {
    if (error.code !== "group_not_found") throw error;
    history.replaceState(null, "", "#");
    showHome(await call("list_groups"));
    say(error.message);
  }
}

window.onhashchange = () => { if (session) run($("refresh-group"), loadView); };
$("refresh-groups").onclick = () => run($("refresh-groups"), loadView);
$("refresh-group").onclick = () => run($("refresh-group"), loadView);

const plural = (n, word) => `${n} ${word}${n === 1 ? "" : "s"}`;

/* ---------- Group list ---------- */
function showHome(groups) {
  if (!session || groupInUrl()) return; // moved on while this was loading
  shownGroup = null;
  $("home").hidden = false;
  $("group").hidden = true;
  $("groups").replaceChildren(groups.length
    ? el("ul", { className: "rows card" }, ...groups.map(groupRow))
    : el("p", { className: "card", textContent: "No groups yet. Start the first one above." }));
}

function groupRow(group) {
  const status = !group.joined ? "Not joined"
    : group.waiting ? `${plural(group.waiting, "poll")} to vote on` : "Joined";
  return el("li", {},
    el("a", { href: "#group-" + group.id, textContent: group.name }),
    el("small", { textContent: `${plural(group.members, "member")}. ${status}` }));
}

$("group-form").onsubmit = (event) => {
  event.preventDefault();
  const form = event.target;
  run(form.querySelector("[type=submit]"), async () => {
    const name = form.elements.name.value.trim();
    if (!name) throw new Error("Enter a group name.");
    const id = await call("create_group", { group_name: name });
    form.reset();
    $("new-group").open = false;
    location.hash = "group-" + id; // loads the group
  });
};

/* ---------- One group ---------- */
function showGroup(group) {
  if (shownGroup !== group.id) {
    shownGroup = group.id;
    resetPollForm();
    $("members").open = false;
  }
  $("home").hidden = true;
  $("group").hidden = false;
  $("group-name").textContent = group.name;
  $("join").hidden = group.joined;
  $("inside").hidden = !group.joined;
  $("group-info").textContent = `${plural(group.members, "member")}. ` + (!group.joined
    ? "Join to see its polls and vote."
    : group.founder
      ? "You're the founder."
      : `The founder knows you only as ${group.codename}, and can see whether you've voted but never what you chose.`);
  if (!group.joined) return;

  $("leave").hidden = group.founder;
  $("delete-group").hidden = $("members").hidden = !group.founder;
  $("members-note").textContent = "Members appear under random codenames. You can kick anyone who has kept a "
    + `poll waiting for ${plural(group.inactive_hours, "hour")} or more.`;
  $("roster").replaceChildren(...(group.roster || []).map((member) => memberRow(group, member)));
  $("polls").replaceChildren(...(group.polls.length
    ? group.polls.map((poll) => pollCard(group, poll))
    : [el("p", { className: "card", textContent: "No polls yet. Start the first one above." })]));
}

function memberRow(group, member) {
  const hours = member.waiting_hours;
  const time = hours < 1 ? "less than an hour" : hours < 48 ? plural(hours, "hour") : plural(Math.floor(hours / 24), "day");
  const row = el("li", {}, el("div", {},
    member.codename + (member.me ? " (you)" : ""),
    el("small", { textContent: member.waiting
      ? `Hasn't voted on ${plural(member.waiting, "open poll")}, waiting ${time}`
      : "Up to date" })));
  if (member.inactive) {
    const kick = el("button", { type: "button", className: "quiet danger", textContent: "Kick" });
    kick.setAttribute("aria-label", "Kick " + member.codename);
    kick.onclick = () => {
      if (!confirm(`Kick ${member.codename}? Polls will stop waiting for them. They can join again later.`)) return;
      run(kick, async () => {
        await call("kick_member", { target_group: group.id, target_member: member.id });
        await loadView();
      });
    };
    row.append(kick);
  }
  return row;
}

$("join").onclick = () => run($("join"), async () => {
  await call("join_group", { target_group: shownGroup });
  await loadView();
});

function leaveVia(button, name, question) {
  button.onclick = () => {
    if (!confirm(question)) return;
    run(button, async () => {
      await call(name, { target_group: shownGroup });
      history.replaceState(null, "", "#");
      await loadView();
    });
  };
}
leaveVia($("leave"), "leave_group", "Leave this group? Votes you've already cast still count.");
leaveVia($("delete-group"), "delete_group", "Delete this group and all its polls for everyone?");

/* ---------- Polls ---------- */
function pollCard(group, poll) {
  const status = poll.ended ? `Ended with ${plural(poll.votes, "vote")}.`
    : poll.waiting_on ? `${plural(poll.votes, "vote")} so far, waiting on ${poll.waiting_on}. Results show when everyone has voted.`
    : `${plural(poll.votes, "vote")} so far. Needs at least ${group.min_votes} to end, so nobody's choice can be worked out.`;
  const foot = el("div", { className: "foot" }, el("span", { textContent: status }));
  if (poll.mine) {
    const remove = el("button", { type: "button", className: "quiet danger", textContent: "Delete my poll" });
    remove.onclick = () => {
      if (!confirm("Delete this poll and all its votes?")) return;
      run(remove, async () => { await call("delete_poll", { target_poll: poll.id }); await loadView(); });
    };
    foot.append(remove);
  }
  return el("article", { className: "card" }, el("h3", { textContent: poll.question }),
    poll.ended ? results(poll)
      : poll.voted ? el("p", { className: "voted", textContent: "Your vote is in." })
      : ballot(poll),
    foot);
}

function results(poll) {
  return el("ul", { className: "results" }, ...poll.options.map((option) => {
    const share = Math.round((option.votes / poll.votes) * 100);
    const row = el("li", {},
      el("span", { textContent: option.label }),
      el("span", { textContent: `${option.votes} (${share}%)` }));
    row.style.setProperty("--share", share + "%");
    return row;
  }));
}

function ballot(poll) {
  const choices = el("div", { className: "choices" }, ...poll.options.map((option) =>
    el("label", { className: "choice" },
      el("input", { type: "radio", name: "choice", value: option.id, required: true }),
      el("span", { textContent: option.label }))));
  choices.setAttribute("role", "radiogroup");
  choices.setAttribute("aria-label", poll.question);
  const submit = el("button", { type: "submit", textContent: "Cast vote" });
  const form = el("form", {}, choices,
    el("p", { className: "note", textContent: "Votes are final. Nothing records which one is yours, so it can't be changed later." }),
    submit);
  form.onsubmit = (event) => {
    event.preventDefault();
    run(submit, async () => {
      await call("cast_vote", { target_option: new FormData(form).get("choice") });
      await loadView();
    });
  };
  return form;
}

/* ---------- New poll ---------- */
function addOption() {
  const n = $("option-inputs").children.length + 1;
  const input = el("input", { name: "option", maxLength: 100, required: n <= 2, placeholder: `Option ${n}` });
  input.setAttribute("aria-label", `Option ${n}`);
  $("option-inputs").append(input);
  $("add-option").hidden = n >= MAX_OPTIONS;
  return input;
}

function resetPollForm() {
  $("poll-form").reset();
  $("option-inputs").replaceChildren();
  addOption();
  addOption();
  $("new-poll").open = false;
}

$("add-option").onclick = () => addOption().focus();

$("poll-form").onsubmit = (event) => {
  event.preventDefault();
  const data = new FormData(event.target);
  run(event.submitter || event.target.querySelector("[type=submit]"), async () => {
    const question = data.get("question").trim();
    if (!question) throw new Error("Enter a question.");
    await call("create_poll", { target_group: shownGroup, question, options: data.getAll("option") });
    resetPollForm();
    await loadView();
  });
};

/* ---------- Start ---------- */
resetPollForm();
if (!config.url || !config.key) {
  $("setup").hidden = false;
} else {
  try { session = JSON.parse(localStorage.getItem(STORE)); } catch { /* start logged out */ }
  showAuth(false);
  render();
  if (session) run($("refresh-group"), loadView);
}
