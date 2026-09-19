import { useEffect, useState } from 'react';
import axios from './conf';

export function useFetch(url, fallback = null) {
  const [data, setData] = useState(fallback);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState(null);
  const [nonce, setNonce] = useState(0);

  useEffect(() => {
    let live = true;
    setLoading(true);
    axios
      .get(url)
      .then((r) => live && setData(r.data))
      .catch((e) => live && setError(e.response?.data?.error || 'Failed to load'))
      .finally(() => live && setLoading(false));
    return () => {
      live = false;
    };
  }, [url, nonce]);

  return { data, loading, error, reload: () => setNonce((n) => n + 1) };
}

export function ErrorCard({ message }) {
  return (
    <div className="card">
      <div className="alert alert-error">{message}</div>
      <a className="btn" href="/">
        Back to Home
      </a>
    </div>
  );
}
