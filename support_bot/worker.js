// Бот поддержки Пульта: вопросы людей -> владельцу, ответ реплаем -> человеку.
const HELLO = "Здравствуйте! Это поддержка приложения «Пульт».\nНапишите вопрос одним сообщением — можно со скриншотом. Ответим здесь же.";
export default {
  async fetch(req, env) {
    if (req.method !== "POST" || req.headers.get("X-Telegram-Bot-Api-Secret-Token") !== env.HOOK_SECRET)
      return new Response("ok");
    const u = await req.json(), m = u.message;
    if (!m || m.chat.type !== "private") return new Response("ok");
    const tg = (method, body) => fetch(`https://api.telegram.org/bot${env.BOT_TOKEN}/${method}`,
      { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) }).then(r => r.json());
    const owner = String(m.chat.id) === env.OWNER;
    if (owner) {
      const r = m.reply_to_message, id = r && ((r.text || r.caption || "").match(/id:(\d+)/) || [])[1];
      if (!id) { await tg("sendMessage", { chat_id: m.chat.id, text: "Сюда приходят вопросы. Чтобы ответить — сделай реплай на вопрос." }); return new Response("ok"); }
      const res = await tg("copyMessage", { chat_id: id, from_chat_id: m.chat.id, message_id: m.message_id });
      await tg("sendMessage", { chat_id: m.chat.id, reply_to_message_id: m.message_id, text: res.ok ? "Отправлено" : "Не доставлено: " + (res.description || "") });
      return new Response("ok");
    }
    if (m.text === "/start") { await tg("sendMessage", { chat_id: m.chat.id, text: HELLO }); return new Response("ok"); }
    const f = m.from, who = `${[f.first_name, f.last_name].filter(Boolean).join(" ")}${f.username ? " @" + f.username : ""} · id:${f.id}`;
    let res;
    if (m.text) res = await tg("sendMessage", { chat_id: env.OWNER, text: `${who}\n\n${m.text}` });
    else res = await tg("copyMessage", { chat_id: env.OWNER, from_chat_id: m.chat.id, message_id: m.message_id, caption: `${who}${m.caption ? "\n\n" + m.caption : ""}` });
    await tg("sendMessage", { chat_id: m.chat.id, text: res.ok ? "Получили, ответим здесь же." : "Не удалось отправить, попробуйте ещё раз." });
    return new Response("ok");
  }
};
