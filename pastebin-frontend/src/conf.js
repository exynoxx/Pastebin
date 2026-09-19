import axios from 'axios';

axios.defaults.baseURL = '/api';

axios.interceptors.response.use(undefined, (error) => {
  if (error.response?.status === 403 && error.response.headers?.['x-banned']) {
    window.location.replace('/banned');
  }
  return Promise.reject(error);
});

export default axios;
