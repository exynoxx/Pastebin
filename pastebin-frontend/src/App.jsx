import { useState } from 'react';
import { BrowserRouter as Router, Routes, Route, useNavigate, useParams } from 'react-router-dom';

import { Admin } from './pages/Admin';
import { PasteList } from './components/PasteList';
import { Loading } from './components/Loading';
import { TextPasteView } from './components/TextPasteView';
import { FilePasteView, FileDetails } from './components/FilePasteView';
import { MAX_UPLOAD_BYTES, formatBytes } from './utils/format';
import { useFetch, ErrorCard } from './useFetch';

import axios from './conf';

function Alert({ message, onCopy, onView }) {
  if (!message) return null;

  return (
    <div className={`alert alert-${message.type}`}>
      {message.text}
      {message.url && (
        <div className="url-display">
          <span>{message.url}</span>
          <div>
            <button className="copy-btn" onClick={() => onCopy(message.url)}>
              Copy
            </button>
            <button
              className="copy-btn"
              style={{ marginLeft: '5px', background: '#9c6644' }}
              onClick={() => onView(message.id)}
            >
              View
            </button>
          </div>
        </div>
      )}
    </div>
  );
}

function FileUploadSection({ onFileUpload, onFolderUpload, loading }) {
  const handleFileInputChange = (e) => {
    const files = Array.from(e.target.files);
    if (files.length > 0) {
      onFileUpload(files[0]);
    }
    e.target.value = '';
  };

  const handleFolderInputChange = (e) => {
    if (e.target.files.length > 0) {
      onFolderUpload(e.target.files);
    }
    e.target.value = '';
  };

  return (
    <div className="file-upload-section">
      <label className="btn-file-upload">
        📎 Choose File
        <input
          type="file"
          style={{ display: 'none' }}
          onChange={handleFileInputChange}
          disabled={loading}
          accept="*/*"
        />
      </label>
      <label className="btn-file-upload">
        📁 Choose Folder
        <input
          type="file"
          style={{ display: 'none' }}
          onChange={handleFolderInputChange}
          disabled={loading}
          webkitdirectory=""
          multiple
        />
      </label>
      <span className="file-help">or drag and drop a file below — max {formatBytes(MAX_UPLOAD_BYTES)}</span>
    </div>
  );
}

function FileInfo({ uploadedFile, onClear }) {
  if (!uploadedFile) return null;

  const isImage = uploadedFile.contentType?.startsWith('image/');
  const rawUrl = `/api/files/${uploadedFile.id}/raw`;

  return (
    <div className="file-info">
      {isImage ? (
        <a className="image-preview" href={rawUrl} target="_blank" rel="noreferrer" title="Open full size">
          <img src={rawUrl} alt={uploadedFile.originalName} loading="lazy" />
        </a>
      ) : (
        <FileDetails file={uploadedFile} />
      )}
      <div className="file-actions">
        <a
          className="btn-download"
          href={`/api/files/${uploadedFile.id}/download`}
          download={uploadedFile.originalName}
        >
          📥 Download File
        </a>
        <button type="button" className="btn-clear" onClick={onClear}>
          🗑️ Clear & Start Over
        </button>
      </div>
    </div>
  );
}

function PasteForm({ onPasteCreated }) {
  const [title, setTitle] = useState('');
  const [content, setContent] = useState('');
  const [visibility, setVisibility] = useState('public');
  const [loading, setLoading] = useState(false);
  const [message, setMessage] = useState(null);
  const [isDragOver, setIsDragOver] = useState(false);
  const [uploadedFile, setUploadedFile] = useState(null);
  const navigate = useNavigate();

  const overLimit = (bytes, what) => {
    if (bytes <= MAX_UPLOAD_BYTES) return false;
    setMessage({
      type: 'error',
      text: `${what} is ${formatBytes(bytes)}, which exceeds the ${formatBytes(MAX_UPLOAD_BYTES)} upload limit.`
    });
    return true;
  };

  const uploadTo = async (url, formData, label) => {
    setLoading(true);
    try {
      const { data } = await axios.post(url, formData, {
        headers: { 'Content-Type': 'multipart/form-data' },
        onUploadProgress: (e) =>
          setMessage({
            type: 'info',
            text: `${label}... ${Math.round((e.loaded * 100) / e.total)}%`
          })
      });
      setUploadedFile(data);
      return data;
    } catch (error) {
      setMessage({ type: 'error', text: error.response?.data?.error || 'Upload failed' });
      return null;
    } finally {
      setLoading(false);
    }
  };

  const handleFileUpload = async (file) => {
    if (overLimit(file.size, 'File')) return;

    const formData = new FormData();
    formData.append('file', file);
    formData.append('visibility', visibility);

    const result = await uploadTo('/files/upload', formData, 'Uploading');
    if (!result) return;

    if (!title.trim()) setTitle(file.name);
    setContent(
      `[FILE ATTACHMENT]\nFile: ${result.originalName}\nSize: ${formatBytes(result.size)}\nType: ${result.contentType}\nUploaded: ${new Date(result.uploadedAt).toLocaleString()}\n\nFile ID: ${result.id}`
    );
    setMessage({
      type: 'success',
      text: `File "${result.originalName}" uploaded successfully!`,
      url: `${window.location.origin}/files/${result.id}`,
      id: result.id
    });
  };

  const handleFolderUpload = async (fileList) => {
    const files = Array.from(fileList);
    if (files.length === 0) return;

    if (overLimit(files.reduce((sum, f) => sum + f.size, 0), 'Folder')) return;

    const folderName = (files[0].webkitRelativePath || files[0].name).split('/')[0] || 'folder';

    const formData = new FormData();
    files.forEach((file) => {
      formData.append('files', file, file.webkitRelativePath || file.name);
    });
    formData.append('folderName', folderName);
    formData.append('visibility', visibility);

    const result = await uploadTo('/files/upload-folder', formData, 'Zipping & uploading folder');
    if (!result) return;

    if (!title.trim()) setTitle(result.originalName);
    setContent(
      `[FOLDER ARCHIVE]\nFolder: ${folderName}\nFiles: ${files.length}\nArchive: ${result.originalName}\nSize: ${formatBytes(result.size)}\nType: ${result.contentType}\n\nFile ID: ${result.id}`
    );
    setMessage({
      type: 'success',
      text: `Folder "${folderName}" (${files.length} files) zipped and uploaded successfully!`,
      url: `${window.location.origin}/files/${result.id}`,
      id: result.id
    });
  };

  const handleSubmit = async (e) => {
    e.preventDefault();

    if (!content.trim()) {
      setMessage({ type: 'error', text: 'Content cannot be empty' });
      return;
    }

    setLoading(true);
    setMessage(null);

    try {
      const pasteResponse = uploadedFile
        ? await axios.post('/files/create-paste-from-file', {
            fileId: uploadedFile.id,
            title: title.trim(),
            includeContent: false,
            visibility
          })
        : await axios.post('/pastes', {
            title: title.trim(),
            content: content,
            visibility
          });

      setMessage({
        type: 'success',
        text: 'Paste created successfully!',
        url: `${window.location.origin}/paste/${pasteResponse.data.id}`,
        id: pasteResponse.data.id
      });

      setTitle('');
      setContent('');
      setVisibility('public');
      setUploadedFile(null);

      if (onPasteCreated) {
        onPasteCreated();
      }
    } catch (error) {
      const data = error.response?.data;
      if (error.response?.status === 429) {
        const secs = Number(data?.retryAfterSeconds) || Number(error.response.headers?.['retry-after']) || 0;
        setMessage({
          type: 'warning',
          text: `⏳ ${data?.error || "You're creating pastes too quickly. Please slow down."}${secs ? ` Try again in ${secs}s.` : ''}`
        });
      } else {
        setMessage({ type: 'error', text: data?.error || 'Failed to create paste' });
      }
    } finally {
      setLoading(false);
    }
  };

  const handleDrop = (e) => {
    e.preventDefault();
    setIsDragOver(false);

    const files = Array.from(e.dataTransfer.files);
    if (files.length > 0) {
      handleFileUpload(files[0]);
    }
  };

  const handleDragOver = (e) => {
    e.preventDefault();
    setIsDragOver(true);
  };

  const handleDragLeave = (e) => {
    e.preventDefault();
    setIsDragOver(false);
  };

  const clearContent = () => {
    setContent('');
    setTitle('');
    setUploadedFile(null);
    setMessage(null);
  };

  const copyToClipboard = (text) => {
    navigator.clipboard.writeText(text).then(() => {
      alert('URL copied to clipboard!');
    });
  };

  const viewPaste = (id) => {
    navigate(message.url.includes('/files/') ? `/files/${id}` : `/paste/${id}`);
  };

  return (
    <div className="card">
      <h2>Create New Paste</h2>

      <Alert message={message} onCopy={copyToClipboard} onView={viewPaste} />

      <FileInfo uploadedFile={uploadedFile} onClear={clearContent} />

      <form onSubmit={handleSubmit}>
        <div className="form-group">
          <label htmlFor="title">Title</label>
          <input
            type="text"
            id="title"
            value={title}
            onChange={(e) => setTitle(e.target.value)}
            placeholder="Enter paste title (optional)"
          />
        </div>

        <div className="form-group">
          <label htmlFor="visibility-toggle">Visibility</label>
          <div className="visibility-toggle">
            <button
              type="button"
              id="visibility-toggle"
              className={`toggle-switch ${visibility === 'private' ? 'private' : ''}`}
              role="switch"
              aria-checked={visibility === 'private'}
              onClick={() => setVisibility(visibility === 'private' ? 'public' : 'private')}
            >
              <span className="toggle-knob" />
            </button>
            <span className="toggle-label">
              {visibility === 'private'
                ? '🔒 Private — unlisted, only reachable by link'
                : '🌐 Public — shown in the recent list'}
            </span>
          </div>
        </div>

        <div className="form-group">
          <label htmlFor="content">Content</label>

          <FileUploadSection
            onFileUpload={handleFileUpload}
            onFolderUpload={handleFolderUpload}
            loading={loading}
          />

          <div
            className={`textarea-container ${isDragOver ? 'drag-over' : ''}`}
            onDrop={handleDrop}
            onDragOver={handleDragOver}
            onDragLeave={handleDragLeave}
          >
            <textarea
              id="content"
              value={content}
              onChange={(e) => setContent(e.target.value)}
              placeholder="Paste your content here... or drag and drop any file!"
              required
            />
            {isDragOver && (
              <div className="drag-overlay">
                <div className="drag-message">
                  📎 Drop your file here
                </div>
              </div>
            )}
          </div>
        </div>

        <button type="submit" className="btn" disabled={loading}>
          {loading ? 'Creating...' : 'Create Paste'}
        </button>
      </form>
    </div>
  );
}

function Home() {
  const { data: recentPastes, loading, reload } = useFetch('/pastes', []);
  const navigate = useNavigate();

  const handlePasteClick = (paste) => {
    navigate(paste.kind === 'file' ? `/files/${paste.id}` : `/paste/${paste.id}`);
  };

  return (
    <div className="main-content">
      <PasteForm onPasteCreated={reload} />

      <div className="card">
        <h3>Recent Pastes</h3>
        <PasteList pastes={recentPastes} loading={loading} onPasteClick={handlePasteClick} />
      </div>
    </div>
  );
}

function PasteView() {
  const { id } = useParams();
  const { data: paste, loading, error } = useFetch(`/pastes/${id}`);
  const navigate = useNavigate();

  if (loading) return <Loading text="Loading paste..." />;
  if (error) return <ErrorCard message={error} />;
  return <TextPasteView paste={paste} navigate={navigate} />;
}

function FileView() {
  const { id } = useParams();
  const { data: file, loading, error } = useFetch(`/files/${id}`);
  const navigate = useNavigate();

  if (loading) return <Loading text="Loading file..." />;
  if (error) return <ErrorCard message={error} />;
  return <FilePasteView file={file} navigate={navigate} />;
}

function App() {
  return (
    <Router>
      <div className="container">
        <Routes>
          <Route path="/" element={<Home />} />
          <Route path="/paste/:id" element={<PasteView />} />
          <Route path="/files/:id" element={<FileView />} />
          <Route path="/admin" element={<Admin />} />
          <Route
            path="/banned"
            element={
              <div className="card">
                <h2>🚫 Banned</h2>
                <p>Nice try. But now you're banned.</p>
              </div>
            }
          />
        </Routes>
      </div>
    </Router>
  );
}

export default App;
