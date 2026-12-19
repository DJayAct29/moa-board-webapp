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

// ---------- 공용 저장소(Supabase) 연결 ----------

const PHOTO_BUCKET = "card-photos";
const db = connect();

// config.js의 값으로 연결한다. 연결할 수 없으면 화면 맨 위에 이유를 띄우고 null을 돌려준다
function connect() {
  if (!SUPABASE_URL || !SUPABASE_KEY) {
    showSetupNotice("공용 저장소가 아직 연결되지 않았습니다", "config.js에 Supabase 주소와 키를 넣어 주세요");
    return null;
  }
  if (SUPABASE_KEY.startsWith("sb_secret_")) {
    showSetupNotice("비밀 키가 들어 있습니다", "config.js에는 sb_publishable_ 키만 넣고, 노출된 비밀 키는 새로 발급하세요");
    return null;
  }
  if (!window.supabase) {
    showSetupNotice("저장소 프로그램을 불러오지 못했습니다", "인터넷 연결을 확인하고 새로고침해 주세요");
    return null;
  }
  return window.supabase.createClient(SUPABASE_URL, SUPABASE_KEY);
}

function showSetupNotice(title, detail) {
  const bar = el("div", "setup-notice");
  bar.append(el("strong", null, title), " — " + detail);
  document.body.prepend(bar);
}

function needDb() {
  if (!db) throw new Error("공용 저장소에 연결되지 않았습니다");
  return db;
}

// Supabase가 알려 준 오류를 화면에 보여 줄 한국어 메시지로 바꾼다
const ERROR_TEXT = {
  user_already_exists: "이미 가입된 이메일입니다. 로그인 탭에서 들어오세요.",
  email_exists: "이미 가입된 이메일입니다. 로그인 탭에서 들어오세요.",
  invalid_credentials: "이메일 또는 비밀번호가 맞지 않습니다.",
  email_not_confirmed: "아직 이메일 확인이 끝나지 않았습니다. 받은 메일의 링크를 눌러 주세요.",
  email_address_invalid: "쓸 수 없는 이메일 주소입니다.",
  email_address_not_authorized: "이 주소로는 확인 메일을 보낼 수 없습니다. 보드 관리자에게 알려 주세요.",
  over_email_send_rate_limit: "확인 메일을 너무 많이 보냈습니다. 잠시 뒤 다시 해 주세요.",
  over_request_rate_limit: "요청이 너무 많습니다. 잠시 뒤 다시 해 주세요.",
  weak_password: "더 안전한 비밀번호로 정해 주세요. 6자 이상이어야 합니다.",
  signup_disabled: "지금은 새로 가입할 수 없습니다.",
  email_provider_disabled: "지금은 이메일로 가입할 수 없습니다.",
  23503: "보드를 찾을 수 없습니다",
  23514: "입력한 내용이 너무 길거나 형식이 맞지 않습니다",
  // 아래는 supabase.sql의 card_block_code가 정한 코드
  MB001: "주인이 보드를 잠갔습니다",
  MB002: "이 보드는 사진을 받지 않습니다",
  MB003: "카드가 300장으로 가득 찼습니다",
  MB004: "지금 카드가 몰리고 있습니다. 1분 뒤에 다시 붙여 주세요",
  // 사진 저장소는 이유를 나누지 않고 403으로만 거절한다
  403: "지금은 이 보드에 사진을 올릴 수 없습니다",
};

// 결과에서 data만 꺼낸다. 실패했으면 보여 줄 메시지로 Error를 던진다
function unwrap({ data, error }) {
  if (!error) return data;
  console.error(error);
  const offline = /fetch|network/i.test(error.message || "");
  throw new Error(ERROR_TEXT[error.code] || ERROR_TEXT[error.statusCode] || (offline ? "인터넷 연결을 확인해 주세요" : "잠시 뒤 다시 해 주세요"));
}

// ---------- 계정 ----------

// 이 함수들은 실패하면 화면에 그대로 보여 줄 한국어 메시지로 Error를 던진다

// 바로 로그인되면 true, 확인 메일을 눌러야 하면 false를 돌려준다
async function signUp(email, password) {
  const data = unwrap(await needDb().auth.signUp({
    email: email.trim(), password,
    options: { emailRedirectTo: new URL("dashboard.html", location.href).href },
  }));
  return Boolean(data.session);
}

async function signIn(email, password) {
  unwrap(await needDb().auth.signInWithPassword({ email: email.trim(), password }));
}

// 이 기기에서만 로그아웃한다
async function signOut() {
  unwrap(await needDb().auth.signOut({ scope: "local" }));
}

async function currentUser() {
  if (!db) return null;
  const { data } = await db.auth.getSession();
  return data.session ? { id: data.session.user.id, email: data.session.user.email } : null;
}

// ---------- 보드 ----------

// 내 보드, 최신순. 보드마다 card_count(카드 수)가 붙어 있다
async function listMyBoards() {
  return unwrap(await needDb().rpc("list_my_boards"));
}

async function createBoard({ title, description }) {
  return unwrap(await needDb().from("boards").insert({ title, description: description || null })
    .select("id, title, description, created_at").single());
}

// 없는 보드면 null. is_owner는 지금 로그인한 사람이 주인인지 알려 준다
async function getBoard(id) {
  if (!/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(id)) return null;
  return unwrap(await needDb().rpc("get_board", { p_board_id: id }))[0] || null;
}

// changes: { is_locked, photos_allowed } 중 바꿀 것만. 보드 주인만 바꿀 수 있다
async function updateBoard(id, changes) {
  const updated = unwrap(await needDb().from("boards").update(changes).eq("id", id).select("id"));
  if (!updated.length) throw new Error("보드 주인만 바꿀 수 있습니다");
}

// ---------- 카드 ----------

// 최신 300장만 온다. 더 필요하면 "더 보기" 페이지 나누기를 붙인다
async function listCards(boardId) {
  return unwrap(await needDb().rpc("list_cards", { p_board_id: boardId }));
}

// photo는 줄인 JPEG 파일(Blob) 또는 null
async function addCard({ board_id, author_name, content, color, photo }) {
  let path = null;
  if (photo) {
    path = board_id + "/" + crypto.randomUUID() + ".jpg";
    unwrap(await needDb().storage.from(PHOTO_BUCKET)
      .upload(path, photo, { contentType: "image/jpeg", cacheControl: "31536000" }));
  }
  return unwrap(await needDb().rpc("add_card", {
    p_board_id: board_id, p_author_name: author_name, p_content: content, p_color: color, p_image_path: path,
  }));
}

// 보드 주인만 지울 수 있다. 서버의 RLS 규칙이 막으면 지워진 카드가 0장으로 온다
async function deleteCard(card) {
  const deleted = unwrap(await needDb().from("cards").delete().eq("id", card.id).select("id"));
  if (!deleted.length) throw new Error("이미 지워졌거나 보드 주인이 아닙니다");
  if (card.image_path) {
    const { error } = await db.storage.from(PHOTO_BUCKET).remove([card.image_path]);
    if (error) console.error(error); // 카드는 이미 지워졌으니 화면에는 알리지 않는다
  }
}

function photoUrl(card) {
  return db.storage.from(PHOTO_BUCKET).getPublicUrl(card.image_path).data.publicUrl;
}

// 보드가 바뀌었다는 신호를 주고받는다. 신호에는 내용을 담지 않고, 받은 쪽이 카드를 다시 읽는다.
// 돌려주는 함수를 부르면 다른 사람들에게 신호를 보낸다
function watchBoard(boardId, { onChange, onStatus }) {
  const channel = db.channel("board:" + boardId);
  channel.on("broadcast", { event: "changed" }, onChange)
    .subscribe(status => onStatus(status === "SUBSCRIBED"));
  return () => channel.send({ type: "broadcast", event: "changed", payload: {} });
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
