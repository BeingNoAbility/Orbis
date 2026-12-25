//! Concurrent Range chunked downloader and resumable single-stream fallback.

pub(crate) mod chunked;
pub(crate) mod io;
pub(crate) mod single;

use std::sync::Arc;

use tokio::sync::{Mutex as AsyncMutex, RwLock};

use crate::error::{CoreError, CoreResult};
use crate::models::{ResolvedStream, TransferProgressEvent, TransferStatus};
use crate::proxy::send_preserving_headers;
use crate::storage::provider::StorageProvider;
use crate::transfer::context::{DownloadRequest, TransferContext};
use crate::transfer::manager::now_ms;

pub(super) const MAX_REDIRECT_HOPS: usize = 5;
/// Per-worker write batching buffer (256 KiB) cutting `spawn_blocking` + `pwrite` overhead.
pub(super) const CHUNK_WRITE_BUFFER_BYTES: usize = 256 * 1024;

/// Shared stream resolution state with singleflight refresh on 401/403/410 expiry.
pub(super) struct SharedStreamState {
    provider: Arc<dyn StorageProvider>,
    remote_path: String,
    folder_password: Option<String>,
    stream: RwLock<(ResolvedStream, u64)>,
    refresh_lock: AsyncMutex<()>,
}

impl SharedStreamState {
    pub(super) fn new(
        provider: Arc<dyn StorageProvider>,
        remote_path: String,
        folder_password: Option<String>,
        initial: ResolvedStream,
    ) -> Self {
        Self {
            provider,
            remote_path,
            folder_password,
            stream: RwLock::new((initial, 1)),
            refresh_lock: AsyncMutex::new(()),
        }
    }

    pub(super) async fn current(&self) -> (ResolvedStream, u64) {
        self.stream.read().await.clone()
    }

    pub(super) async fn refresh_if_stale(
        &self,
        failed_epoch: u64,
    ) -> CoreResult<(ResolvedStream, u64)> {
        let _guard = self.refresh_lock.lock().await;
        {
            let current = self.stream.read().await;
            if current.1 != failed_epoch {
                return Ok(current.clone());
            }
        }
        let fresh = self
            .provider
            .resolve_stream(&self.remote_path, self.folder_password.as_deref())
            .await?;
        let mut guard = self.stream.write().await;
        let next_epoch = guard.1.wrapping_add(1);
        *guard = (fresh.clone(), next_epoch);
        Ok((fresh, next_epoch))
    }
}

pub(super) struct UpstreamProbe {
    pub(super) content_length: Option<i64>,
    pub(super) accept_ranges: bool,
    pub(super) etag: Option<String>,
}

async fn probe_upstream(http: &reqwest::Client, resolved: &ResolvedStream) -> UpstreamProbe {
    match send_preserving_headers(
        http,
        reqwest::Method::HEAD,
        resolved,
        None,
        MAX_REDIRECT_HOPS,
    )
    .await
    {
        Ok(resp) if resp.status().is_success() => {
            let content_length = resp
                .headers()
                .get(reqwest::header::CONTENT_LENGTH)
                .and_then(|v| v.to_str().ok())
                .and_then(|v| v.trim().parse::<i64>().ok())
                .or(resolved.content_length);
            let accept_ranges = resp
                .headers()
                .get(reqwest::header::ACCEPT_RANGES)
                .and_then(|v| v.to_str().ok())
                .is_some_and(|v| v.to_ascii_lowercase().contains("bytes"));
            let etag = resp
                .headers()
                .get(reqwest::header::ETAG)
                .or_else(|| resp.headers().get(reqwest::header::LAST_MODIFIED))
                .and_then(|v| v.to_str().ok())
                .map(ToOwned::to_owned);
            UpstreamProbe {
                content_length,
                accept_ranges,
                etag,
            }
        }
        _ => UpstreamProbe {
            content_length: resolved.content_length,
            accept_ranges: false,
            etag: None,
        },
    }
}

pub(crate) async fn run_download(
    ctx: &TransferContext,
    req: DownloadRequest,
) -> CoreResult<(i64, i64)> {
    let tid_init = ctx.task_id.clone();
    let ts_init = now_ms();
    ctx.db
        .run_blocking(move |db| {
            db.update_transfer_status(&tid_init, TransferStatus::Running, None, None, ts_init)
        })
        .await?;
    let _ = ctx.tx.send(TransferProgressEvent {
        task_id: ctx.task_id.clone(),
        transferred_bytes: 0,
        total_bytes: 0,
        speed_bytes_per_sec: 0,
        status: TransferStatus::Running,
        error_code: None,
        error_message: None,
    });

    let sid = req.server_id.clone();
    let rpath = req.remote_path.clone();
    let folder_password = ctx
        .db
        .run_blocking(move |db| db.get_folder_password_for_path(&sid, &rpath))
        .await
        .ok()
        .flatten();
    let resolved = tokio::select! {
        biased;
        () = ctx.control.stopped() => return Err(CoreError::Cancelled),
        res = req.provider.resolve_stream(&req.remote_path, folder_password.as_deref()) => res?,
    };
    let local = std::path::Path::new(&req.local_path);
    if let Some(parent) = local.parent() {
        if !parent.as_os_str().is_empty() {
            tokio::fs::create_dir_all(parent).await.map_err(|e| {
                CoreError::Io(format!("failed to create {}: {e}", parent.display()))
            })?;
        }
    }

    let probe = tokio::select! {
        biased;
        () = ctx.control.stopped() => return Err(CoreError::Cancelled),
        probe = probe_upstream(&req.http, &resolved) => probe,
    };
    let total_bytes = probe.content_length.unwrap_or(0);
    let can_chunk =
        probe.accept_ranges && total_bytes > req.config.min_chunk_size && req.max_concurrency > 1;

    if can_chunk {
        chunked::download_chunked(ctx, req, resolved, folder_password, total_bytes, probe.etag)
            .await
    } else {
        single::download_single_stream(ctx, req, resolved, probe).await
    }
}
