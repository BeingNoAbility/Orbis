//! OpenList server-side offline download task management.

use serde::Deserialize;

use super::OpenListProvider;
use crate::error::{CoreError, CoreResult};
use crate::models::OfflineDownloadTask;

#[derive(Debug, Deserialize)]
struct AddOfflineData {
    #[serde(default)]
    tasks: Vec<OpenListOfflineTask>,
}

#[derive(Debug, Deserialize)]
struct OpenListOfflineTask {
    #[serde(default)]
    id: String,
    #[serde(default)]
    name: String,
    #[serde(default)]
    state: i32,
    #[serde(default)]
    status: String,
    #[serde(default)]
    progress: f64,
    #[serde(default)]
    error: String,
    #[serde(default)]
    total_bytes: i64,
    #[serde(default)]
    creator: String,
}

impl From<OpenListOfflineTask> for OfflineDownloadTask {
    fn from(t: OpenListOfflineTask) -> Self {
        Self {
            id: t.id,
            name: t.name,
            state: t.state,
            status: t.status,
            progress: t.progress,
            error: t.error,
            total_bytes: t.total_bytes,
            creator: t.creator,
        }
    }
}

impl OpenListProvider {
    pub(super) async fn list_offline_tools_impl(&self) -> CoreResult<Vec<String>> {
        let tools = self
            .get_json_opt::<Vec<String>>("/api/public/offline_download_tools")
            .await?;
        Ok(tools.unwrap_or_default())
    }

    pub(super) async fn add_offline_download_impl(
        &self,
        path: &str,
        urls: &[String],
        tool: &str,
        delete_policy: &str,
    ) -> CoreResult<Vec<OfflineDownloadTask>> {
        if urls.is_empty() {
            return Err(CoreError::InvalidArgument(
                "at least one URL is required".to_string(),
            ));
        }
        let remote = self.remote_path(path);
        let policy = if delete_policy.trim().is_empty() {
            "delete_on_upload_succeed"
        } else {
            delete_policy.trim()
        };
        let body = serde_json::json!({
            "path": remote,
            "urls": urls,
            "tool": tool,
            "delete_policy": policy,
        });
        let data: AddOfflineData = self
            .post("/api/fs/add_offline_download", body, path)
            .await?;
        Ok(data
            .tasks
            .into_iter()
            .map(OfflineDownloadTask::from)
            .collect())
    }

    pub(super) async fn list_offline_tasks_impl(&self) -> CoreResult<Vec<OfflineDownloadTask>> {
        let (undone, done) = tokio::try_join!(
            self.get_json_opt::<Vec<OpenListOfflineTask>>("/api/task/offline_download/undone"),
            self.get_json_opt::<Vec<OpenListOfflineTask>>("/api/task/offline_download/done"),
        )?;
        let mut all: Vec<OfflineDownloadTask> = undone
            .unwrap_or_default()
            .into_iter()
            .map(OfflineDownloadTask::from)
            .collect();
        all.extend(
            done.unwrap_or_default()
                .into_iter()
                .map(OfflineDownloadTask::from),
        );
        Ok(all)
    }

    pub(super) async fn cancel_offline_task_impl(&self, tid: &str) -> CoreResult<()> {
        let encoded =
            percent_encoding::utf8_percent_encode(tid, percent_encoding::NON_ALPHANUMERIC);
        self.post_query_mutation(&format!("/api/task/offline_download/cancel?tid={encoded}"))
            .await
    }

    pub(super) async fn delete_offline_task_impl(&self, tid: &str) -> CoreResult<()> {
        let encoded =
            percent_encoding::utf8_percent_encode(tid, percent_encoding::NON_ALPHANUMERIC);
        self.post_query_mutation(&format!("/api/task/offline_download/delete?tid={encoded}"))
            .await
    }

    pub(super) async fn retry_offline_task_impl(&self, tid: &str) -> CoreResult<()> {
        let encoded =
            percent_encoding::utf8_percent_encode(tid, percent_encoding::NON_ALPHANUMERIC);
        self.post_query_mutation(&format!("/api/task/offline_download/retry?tid={encoded}"))
            .await
    }

    pub(super) async fn clear_done_offline_tasks_impl(&self) -> CoreResult<()> {
        self.post_query_mutation("/api/task/offline_download/clear_done")
            .await
    }
}
