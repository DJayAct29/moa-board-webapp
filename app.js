// 모든 페이지가 같이 쓰는 함수 모음

// 카드 색: CSS 클래스 이름 → 화면에 보이는 이름
const CARD_COLORS = {
  butter: "노랑", peach: "살구", mint: "민트",
  sky: "하늘", lilac: "라벤더", paper: "흰색",
};

// 태그를 만든다. 글자는 textContent로 넣어서 HTML로 해석되지 않게 한다.
function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
}

function toast(message) {
  let box = document.querySelector(".toast");
  if (!box) box = document.body.appendChild(el("div", "toast"));
  box.textContent = message;
  box.classList.add("show");
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => box.classList.remove("show"), 2600);
}

// 화면 맨 위에 저장 위치 안내를 띄운다
function showSetupNotice() {
  const bar = el("div", "setup-notice");
  bar.append(el("strong", null, "카드와 보드는 이 브라우저에만 저장됩니다"),
    " — 다른 기기나 다른 브라우저에서는 보이지 않습니다");
  document.body.prepend(bar);
}
showSetupNotice();

// ---------- 저장: 이 브라우저(localStorage)에 모은다 ----------

const KEY = { users: "moa:users", session: "moa:session", boards: "moa:boards", cards: "moa:cards" };
const FULL_MESSAGE = "브라우저 저장 공간이 가득 찼습니다. 사진 없는 카드로 붙이거나 카드를 지워 주세요";

function readList(key) {
  try { return JSON.parse(localStorage.getItem(key)) || []; } catch { return []; }
}

function writeList(key, list) {
  try {
    localStorage.setItem(key, JSON.stringify(list));
  } catch (err) {
    if (err.name === "QuotaExceededError" || err.code === 22) {
      const full = new Error(FULL_MESSAGE);
      full.full = true;
      throw full;
    }
    throw err;
  }
}

function newId() {
  return crypto.randomUUID ? crypto.randomUUID() : Date.now().toString(36) + Math.random().toString(36).slice(2);
}

async function hashPassword(email, password) {
  const bytes = new TextEncoder().encode(email + ":" + password);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest), b => b.toString(16).padStart(2, "0")).join("");
}

// ---------- 계정 ----------

// 이 함수들은 실패하면 화면에 그대로 보여 줄 한국어 메시지로 Error를 던진다
async function signUp(email, password) {
  email = email.trim().toLowerCase();
  if (password.length < 6) throw new Error("비밀번호를 6자 이상으로 정해 주세요.");
  const users = readList(KEY.users);
  if (users.some(u => u.email === email)) throw new Error("이미 가입된 이메일입니다. 로그인 탭에서 들어오세요.");
  const user = { id: newId(), email, password_hash: await hashPassword(email, password) };
  writeList(KEY.users, [...users, user]);
  localStorage.setItem(KEY.session, user.id);
  return { id: user.id, email };
}

async function signIn(email, password) {
  email = email.trim().toLowerCase();
  const hash = await hashPassword(email, password);
  const user = readList(KEY.users).find(u => u.email === email && u.password_hash === hash);
  if (!user) throw new Error("이메일 또는 비밀번호가 맞지 않습니다.");
  localStorage.setItem(KEY.session, user.id);
  return { id: user.id, email };
}

function signOut() {
  localStorage.removeItem(KEY.session);
}

function currentUser() {
  const user = readList(KEY.users).find(u => u.id === localStorage.getItem(KEY.session));
  return user ? { id: user.id, email: user.email } : null;
}

// ---------- 보드 ----------

// 내 보드, 최신순. 보드마다 card_count(카드 수)를 붙인다
function listMyBoards(userId) {
  const cards = readList(KEY.cards);
  return readList(KEY.boards)
    .filter(b => b.owner === userId)
    .sort((a, b) => b.created_at.localeCompare(a.created_at))
    .map(b => ({ ...b, card_count: cards.filter(c => c.board_id === b.id).length }));
}

function createBoard({ title, description }) {
  const user = currentUser();
  if (!user) throw new Error("로그인이 필요합니다");
  const board = { id: newId(), owner: user.id, title, description: description || null, created_at: new Date().toISOString() };
  writeList(KEY.boards, [...readList(KEY.boards), board]);
  return board;
}

function getBoard(id) {
  return readList(KEY.boards).find(b => b.id === id) || null;
}

// ---------- 카드 ----------

// ponytail: 최근 300장만 돌려준다. 더 필요하면 "더 보기" 페이지 나누기를 붙인다
function listCards(boardId) {
  return readList(KEY.cards)
    .map((c, i) => [c, i])
    .filter(([c]) => c.board_id === boardId)
    .sort((a, b) => b[0].created_at.localeCompare(a[0].created_at) || b[1] - a[1])
    .slice(0, 300)
    .map(([c]) => c);
}

function addCard({ board_id, author_name, content, color, image }) {
  const card = { id: newId(), board_id, author_name, content, color, image: image || null, created_at: new Date().toISOString() };
  writeList(KEY.cards, [...readList(KEY.cards), card]);
  return card;
}

// 보드 주인만 지울 수 있다
function deleteCard(id) {
  const cards = readList(KEY.cards);
  const card = cards.find(c => c.id === id);
  if (!card) return;
  const board = getBoard(card.board_id);
  if (!board || board.owner !== currentUser()?.id) throw new Error("보드 주인만 지울 수 있습니다");
  writeList(KEY.cards, cards.filter(c => c.id !== id));
}

function boardLink(id) {
  return new URL("board.html?id=" + id, location.href).href;
}

async function copyText(text) {
  try {
    await navigator.clipboard.writeText(text);
    toast("링크를 복사했습니다");
  } catch {
    prompt("아래 링크를 복사하세요", text);
  }
}

function timeAgo(iso) {
  const sec = Math.round((new Date(iso) - Date.now()) / 1000);
  const rtf = new Intl.RelativeTimeFormat("ko", { numeric: "auto" });
  for (const [unit, size] of [["day", 86400], ["hour", 3600], ["minute", 60]]) {
    if (Math.abs(sec) >= size) return rtf.format(Math.round(sec / size), unit);
  }
  return "방금";
}
