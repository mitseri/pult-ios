// Бот поддержки Пульта: разделы FAQ кнопками, поиск ответа по тексту, иначе — оператор.
// Вопрос -> владельцу (OWNER); его ответ реплаем -> человеку.
import FAQ from "./faq.json";
const HELLO = "Здравствуйте! Это поддержка приложения «Пульт».\nВыберите раздел — там ответы на частые вопросы. Или просто напишите, что случилось.";
const ALL = FAQ.flatMap((c, i) => c.q.map((x, j) => ({ ...x, id: `${i}.${j}` })));
const kb = rows => ({ inline_keyboard: rows });
const MENU = kb([...FAQ.map((c, i) => [{ text: c.t, callback_data: "c" + i }]), [{ text: "Написать оператору", callback_data: "op" }]]);
const AFTER = id => kb([[{ text: "Помогло", callback_data: "ok" }, { text: "Не помогло", callback_data: "op" }], [{ text: "Другие вопросы", callback_data: "m" }]]);
const OPTXT = "Опишите проблему одним сообщением — можно со скриншотом. Оператор ответит здесь же.";
function find(t) {
  t = t.toLowerCase(); let best = null, sc = 0;
  for (const x of ALL) { const s = x.k.split(" ").filter(w => t.includes(w)).length; if (s > sc) { sc = s; best = x } }
  return best;
}
export default {
  async fetch(req, env) {
    if (req.method !== "POST" || req.headers.get("X-Telegram-Bot-Api-Secret-Token") !== env.HOOK_SECRET) return new Response("ok");
    const u = await req.json();
    const tg = (method, body) => fetch(`https://api.telegram.org/bot${env.BOT_TOKEN}/${method}`,
      { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) }).then(r => r.json());
    const done = () => new Response("ok");

    if (u.callback_query) {
      const q = u.callback_query, chat = q.message.chat.id, mid = q.message.message_id, d = q.data;
      await tg("answerCallbackQuery", { callback_query_id: q.id, text: d === "ok" ? "Рады помочь!" : undefined });
      const edit = (text, markup) => tg("editMessageText", { chat_id: chat, message_id: mid, text, reply_markup: markup });
      if (d === "m") await edit(HELLO, MENU);
      else if (d[0] === "c") { const c = FAQ[+d.slice(1)]; await edit(c.t + ": выберите вопрос", kb([...c.q.map((x, j) => [{ text: x.q, callback_data: `q${d.slice(1)}.${j}` }]), [{ text: "Назад", callback_data: "m" }]])); }
      else if (d[0] === "q") { const x = ALL.find(a => a.id === d.slice(1)); if (x) await edit(`${x.q}\n\n${x.a}`, AFTER()); }
      else if (d === "ok") await edit(q.message.text + "\n\nОтлично! Если появятся вопросы — пишите.", kb([[{ text: "Другие вопросы", callback_data: "m" }]]));
      else if (d === "op") {
        await env.KV.put("op:" + chat, "1", { expirationTtl: 86400 });
        const orig = q.message.reply_to_message;
        if (orig && (orig.text || orig.caption || orig.photo || orig.voice)) { await forward(orig); await tg("sendMessage", { chat_id: chat, text: "Передали оператору. Ответ придёт сюда. Можете дописать подробности." }); }
        else await tg("sendMessage", { chat_id: chat, text: OPTXT });
      }
      return done();
    }

    const m = u.message;
    if (!m || m.chat.type !== "private") return done();
    async function forward(msg) {
      const f = msg.from, who = `${[f.first_name, f.last_name].filter(Boolean).join(" ")}${f.username ? " @" + f.username : ""} · id:${f.id}`;
      return msg.text ? tg("sendMessage", { chat_id: env.OWNER, text: `${who}\n\n${msg.text}` })
        : tg("copyMessage", { chat_id: env.OWNER, from_chat_id: msg.chat.id, message_id: msg.message_id, caption: `${who}${msg.caption ? "\n\n" + msg.caption : ""}` });
    }

    if (String(m.chat.id) === env.OWNER) {
      const r = m.reply_to_message, id = r && ((r.text || r.caption || "").match(/id:(\d+)/) || [])[1];
      if (!id) { await tg("sendMessage", { chat_id: m.chat.id, text: "Сюда приходят вопросы. Чтобы ответить — сделай реплай на вопрос." }); return done(); }
      const res = await tg("copyMessage", { chat_id: id, from_chat_id: m.chat.id, message_id: m.message_id });
      await tg("sendMessage", { chat_id: m.chat.id, reply_to_message_id: m.message_id, text: res.ok ? "Отправлено" : "Не доставлено: " + (res.description || "") });
      return done();
    }

    if (m.text === "/start" || m.text === "/menu") { await env.KV.delete("op:" + m.chat.id); await tg("sendMessage", { chat_id: m.chat.id, text: HELLO, reply_markup: MENU }); return done(); }
    if (m.text === "/operator") { await env.KV.put("op:" + m.chat.id, "1", { expirationTtl: 86400 }); await tg("sendMessage", { chat_id: m.chat.id, text: OPTXT }); return done(); }

    const op = await env.KV.get("op:" + m.chat.id);
    const hit = !op && m.text && find(m.text);
    if (hit) { await tg("sendMessage", { chat_id: m.chat.id, reply_to_message_id: m.message_id, text: `Похоже на это:\n\n${hit.q}\n${hit.a}`, reply_markup: AFTER() }); return done(); }
    if (!op) await env.KV.put("op:" + m.chat.id, "1", { expirationTtl: 86400 });
    const res = await forward(m);
    await tg("sendMessage", { chat_id: m.chat.id, text: res.ok ? (op ? "Получили, ответим здесь же." : "Готового ответа нет — передали оператору. Ответ придёт сюда.") : "Не удалось отправить, попробуйте ещё раз." });
    return done();
  }
};
