import React from 'react';

// Where the axios interceptor sends a banned visitor (see conf.js). Deliberately static: every
// API call from a banned address 403s, so this page makes none — nginx serves it straight out of
// index.html and it renders fine for someone the API refuses entirely.
export function Banned() {
  return (
    <div className="card">
      <h2>🚫 Banned</h2>
      <p>Nice try. But now you're banned.</p>
    </div>
  );
}
