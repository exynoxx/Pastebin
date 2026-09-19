import axios from 'axios';

const API_BASE = '/api';

axios.defaults.baseURL = API_BASE;

// A banned client gets 403 + X-Banned on every non-admin API call. Send them to the static
// /banned page rather than letting each screen render its own "failed to load". replace() so the
// Back button doesn't bounce them into another failing page.
axios.interceptors.response.use(undefined, (error) => {
  if (error.response?.status === 403 && error.response.headers?.['x-banned']) {
    window.location.replace('/banned');
  }
  return Promise.reject(error);
});

export default axios;
