"use strict";

const config = window.BALLOT_CONFIG || {};
const $ = (id) => document.getElementById(id);
const MAX_OPTIONS = 10;
const STORE = "secret-ballot";

const ERRORS = {
  account_exists: "That account already exists. Log in instead.",
  not_signed_in: "That username and password don't match an account.",
  already_voted: "You've already voted on this poll.",
  poll_not_found: "That poll no longer exists.",
  need_2_to_10_options: "A poll needs between 2 and 10 options.",
  duplicate_options: "Two of the options are the same.",
};

let session = null; // { username, key }
let signingUp = false;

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
  $("app").hidden = $("account").hidden = !session;
  $("me").textContent = session ? session.username : "";
}

function logOut() {
  session = null;
  localStorage.removeItem(STORE);
  $("polls").replaceChildren();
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
    await loadPolls();
  });
};

/* ---------- Polls ---------- */
async function loadPolls() {
  const polls = await call("list_polls");
  $("polls").replaceChildren(...(polls.length
    ? polls.map(pollCard)
    : [el("p", { className: "card", textContent: "No polls yet. Start the first one above." })]));
}

function pollCard(poll) {
  const title = el("h3", { textContent: poll.question });
  const count = `${poll.total} ${poll.total === 1 ? "vote" : "votes"}`;
  const foot = el("div", { className: "foot" },
    el("span", { textContent: poll.voted ? `${count}. You've voted.` : `${count}. Results show after you vote.` }));

  if (poll.mine) {
    const remove = el("button", { type: "button", className: "quiet", textContent: "Delete my poll" });
    remove.onclick = () => {
      if (!confirm("Delete this poll and all its votes?")) return;
      run(remove, async () => { await call("delete_poll", { poll_id: poll.id }); await loadPolls(); });
    };
    foot.append(remove);
  }
  return el("article", { className: "card" }, title, poll.voted ? results(poll) : ballot(poll), foot);
}

function results(poll) {
  return el("ul", { className: "results" }, ...poll.options.map((option) => {
    const share = Math.round((option.votes / poll.total) * 100);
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
      try {
        await call("cast_vote", { option_id: new FormData(form).get("choice") });
      } catch (error) {
        // Voted in another tab, or the poll was deleted: show the current state too.
        if (["already_voted", "poll_not_found"].includes(error.code)) await loadPolls();
        throw error;
      }
      await loadPolls();
    });
  };
  return form;
}

$("refresh").onclick = () => run($("refresh"), loadPolls);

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
    await call("create_poll", { question, options: data.getAll("option") });
    resetPollForm();
    await loadPolls();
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
  if (session) run($("refresh"), loadPolls);
}
