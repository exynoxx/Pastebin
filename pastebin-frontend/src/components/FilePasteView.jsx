import { formatBytes } from '../utils/format';

const SHOW_LIMIT_BYTES = 30 * 1024 * 1024;

export function FileDetails({ file }) {
  return (
    <>
      <h4>📎 File Information</h4>
      <div className="file-details">
        <div><strong>Name:</strong> {file.originalName}</div>
        <div><strong>Size:</strong> {formatBytes(file.size)}</div>
        <div><strong>Type:</strong> {file.contentType}</div>
        <div><strong>Uploaded:</strong> {new Date(file.uploadedAt).toLocaleString()}</div>
        <div><strong>File ID:</strong> {file.id}</div>
      </div>
    </>
  );
}

export function FilePasteView({ file, navigate }) {
  const canShow = file.size < SHOW_LIMIT_BYTES;
  const showUrl = `/api/files/${file.id}/raw`;
  const isImage = canShow && file.contentType?.startsWith('image/');

  return (
    <div className="paste-view">
      <div className="card">
        <div className="paste-header">
          <div>
            <h2>📎 {file.originalName}</h2>
            <div className="paste-meta">
              Uploaded: {new Date(file.uploadedAt).toLocaleString()}
            </div>
          </div>
          <div className="paste-actions">
            <button className="btn btn-secondary" onClick={() => navigate('/')}>
              New Paste
            </button>
            {canShow && (
              <a className="btn btn-secondary" href={showUrl} target="_blank" rel="noreferrer">
                👁 Show
              </a>
            )}
            <a
              className="btn btn-secondary"
              href={`/api/files/${file.id}/download`}
              download={file.originalName}
            >
              📥 Download File
            </a>
          </div>
        </div>

        {isImage ? (
          <a
            className="image-preview"
            href={showUrl}
            target="_blank"
            rel="noreferrer"
            title="Open full size"
          >
            <img src={showUrl} alt={file.originalName} loading="lazy" />
          </a>
        ) : (
          <div className="file-info">
            <FileDetails file={file} />
            {!canShow && (
              <div className="alert alert-info">
                This file is larger than 30 MB, so it can't be shown in the
                browser — use “Download File” instead.
              </div>
            )}
          </div>
        )}
      </div>
    </div>
  );
}
