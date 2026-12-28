export function settingsPage(user: { name: string; email: string }): string {
  return `<!doctype html>
<title>Settings</title>
<h1>Settings for ${Bun.escapeHTML(user.name)}</h1>
<form method="post" action="/settings">
  <label>Name <input name="name" value="${Bun.escapeHTML(user.name)}"></label>
  <label>Email <input name="email" type="email" value="${Bun.escapeHTML(user.email)}"></label>
  <button type="submit">Submit</button>
</form>`;
}
