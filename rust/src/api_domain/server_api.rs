//! Server management, secrets vault, permissions, offline downloads, and TV QR pairing.

use std::sync::Arc;

use zeroize::Zeroizing;

use crate::api_domain::{core, require_id};
use crate::error::{CoreError, CoreResult};
use crate::models::{
    validate_http_base_url, validate_virtual_path, AccountPermissions, Capabilities,
    OfflineDownloadTask, PairingSessionInfo, ServerConfig, ServerConnectionTestResult, ServerType,
    ShareLinkInfo, StorageSpaceInfo, LOCAL_SERVER_ID,
};
use crate::proxy::pairing::PairingServer;
use crate::state::AppCore;
use crate::storage::local::validate_local_virtual_path;
use crate::transfer::manager::now_ms;

pub(crate) async fn list_servers() -> CoreResult<Vec<ServerConfig>> {
    let core = core()?;
    core.db.run_blocking(|db| db.list_servers()).await
}

pub(crate) async fn upsert_server(mut config: ServerConfig) -> CoreResult<ServerConfig> {
    let core = core()?;
    validate_http_base_url(&config.base_url)?;
    // Scrub plaintext password before touching SQLite (credentials live strictly in OS Keychain).
    config.password.clear();
    if config.created_at <= 0 {
        config.created_at = now_ms();
    }
    config.updated_at = now_ms();
    if config.id.trim().is_empty() {
        config.id = uuid::Uuid::new_v4().to_string();
    }
    let stored = core
        .db
        .run_blocking(move |db| db.upsert_server(&config))
        .await?;
    core.invalidate_provider(&stored.id).await;
    let sid = stored.id.clone();
    core.db
        .run_blocking(move |db| db.invalidate_dir_cache(&sid, None))
        .await?;
    Ok(stored)
}

pub(crate) async fn delete_server(server_id: String) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    core.clear_server_secret(&server_id).await;
    core.db
        .run_blocking(move |db| db.delete_server(&server_id))
        .await
}

pub(crate) async fn reorder_servers(ordered_ids: Vec<String>) -> CoreResult<()> {
    let core = core()?;
    core.db
        .run_blocking(move |db| db.reorder_servers(&ordered_ids))
        .await
}

pub(crate) async fn set_server_auth_token(server_id: String, token: String) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    core.set_server_auth_token(&server_id, token).await;
    Ok(())
}

pub(crate) async fn set_server_totp_secret(
    server_id: String,
    totp_secret: String,
) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    core.set_server_totp_secret(&server_id, totp_secret).await;
    Ok(())
}

pub(crate) async fn submit_server_2fa(server_id: String, otp_code: String) -> CoreResult<String> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    core.submit_server_2fa(&server_id, &otp_code).await
}

pub(crate) async fn set_server_secret(server_id: String, password: String) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    core.set_server_secret(&server_id, password).await;
    Ok(())
}

pub(crate) async fn set_folder_vault_key(hex_key: String) -> CoreResult<()> {
    let bytes = crate::crypto::hex_decode(hex_key.trim()).ok_or_else(|| {
        CoreError::InvalidArgument("folder vault key must be valid hex".to_string())
    })?;
    let key_arr: [u8; 32] = bytes.try_into().map_err(|_| {
        CoreError::InvalidArgument("folder vault key must decode to 32 bytes".to_string())
    })?;
    let key = Zeroizing::new(key_arr);
    let core = core()?;
    core.db
        .run_blocking(move |db| db.set_folder_key(*key).map(|_| ()))
        .await
}

pub(crate) async fn clear_server_secret(server_id: String) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    core.clear_server_secret(&server_id).await;
    Ok(())
}

pub(crate) async fn test_server_connection(config: ServerConfig) -> CoreResult<Capabilities> {
    validate_http_base_url(&config.base_url)?;
    let provider = match AppCore::global() {
        Ok(c) => c.build_provider(&config)?,
        Err(_) => crate::storage::build_provider(&config)?,
    };
    provider.test_connection().await?;
    Ok(provider.capabilities())
}

pub(crate) async fn test_server_connection_with_otp(
    config: ServerConfig,
    otp_code: Option<String>,
    totp_secret: Option<String>,
) -> CoreResult<ServerConnectionTestResult> {
    validate_http_base_url(&config.base_url)?;
    let clean_totp = totp_secret
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let provider = match AppCore::global() {
        Ok(c) => c.build_provider_with_auth(&config, None, clean_totp)?,
        Err(_) => {
            let clients = crate::storage::HttpClients::new()?;
            crate::storage::build_provider_with_clients_and_auth(
                &config, &clients, None, clean_totp,
            )?
        }
    };
    let clean_otp = otp_code
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let auth_token = if let Some(code) = clean_otp {
        if config.server_type == ServerType::OpenList {
            Some(provider.authenticate_with_otp(&code).await?)
        } else {
            provider.test_connection().await?;
            None
        }
    } else {
        provider.test_connection().await?;
        provider.current_auth_token().await
    };
    Ok(ServerConnectionTestResult {
        capabilities: provider.capabilities(),
        auth_token,
    })
}

pub(crate) async fn get_storage_space(
    server_id: String,
    path: Option<String>,
) -> CoreResult<Option<StorageSpaceInfo>> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    let target = match path.map(|p| p.trim().to_string()).filter(|p| !p.is_empty()) {
        Some(p) if server_id == LOCAL_SERVER_ID => validate_local_virtual_path(&p)?,
        Some(p) => validate_virtual_path(&p)?,
        None => "/".to_string(),
    };
    provider.storage_space(&target).await
}

pub(crate) async fn get_server_permissions(
    server_id: String,
    path: Option<String>,
) -> CoreResult<AccountPermissions> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    match path.map(|p| p.trim().to_string()).filter(|p| !p.is_empty()) {
        Some(p) => {
            let normalized = if server_id == LOCAL_SERVER_ID {
                validate_local_virtual_path(&p)?
            } else {
                validate_virtual_path(&p)?
            };
            provider.path_permissions(&normalized).await
        }
        None => provider.permissions().await,
    }
}

pub(crate) async fn resolve_share_link(
    server_id: String,
    path: String,
    password: Option<String>,
) -> CoreResult<ShareLinkInfo> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    let normalized = if server_id == LOCAL_SERVER_ID {
        validate_local_virtual_path(&path)?
    } else {
        validate_virtual_path(&path)?
    };
    let provider = core.provider_for(&server_id).await?;
    let pwd = match password.filter(|p| !p.is_empty()) {
        Some(p) => Some(p),
        None => {
            let sid = server_id.clone();
            let norm = normalized.clone();
            core.db
                .run_blocking(move |db| db.get_folder_password_for_path(&sid, &norm))
                .await?
        }
    };
    provider
        .resolve_share_link(&normalized, pwd.as_deref())
        .await
}

pub(crate) async fn list_offline_download_tools(server_id: String) -> CoreResult<Vec<String>> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    provider.list_offline_download_tools().await
}

pub(crate) async fn add_offline_download(
    server_id: String,
    path: String,
    urls: Vec<String>,
    tool: String,
    delete_policy: String,
) -> CoreResult<Vec<OfflineDownloadTask>> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    let normalized = validate_virtual_path(&path)?;
    let provider = core.provider_for(&server_id).await?;
    provider
        .add_offline_download(&normalized, &urls, &tool, &delete_policy)
        .await
}

pub(crate) async fn list_offline_tasks(server_id: String) -> CoreResult<Vec<OfflineDownloadTask>> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    provider.list_offline_tasks().await
}

pub(crate) async fn cancel_offline_task(server_id: String, tid: String) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    require_id(&tid, "tid")?;
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    provider.cancel_offline_task(&tid).await
}

pub(crate) async fn delete_offline_task(server_id: String, tid: String) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    require_id(&tid, "tid")?;
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    provider.delete_offline_task(&tid).await
}

pub(crate) async fn retry_offline_task(server_id: String, tid: String) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    require_id(&tid, "tid")?;
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    provider.retry_offline_task(&tid).await
}

pub(crate) async fn clear_done_offline_tasks(server_id: String) -> CoreResult<()> {
    require_id(&server_id, "server_id")?;
    let core = core()?;
    let provider = core.provider_for(&server_id).await?;
    provider.clear_done_offline_tasks().await
}

pub(crate) async fn start_tv_pairing() -> CoreResult<PairingSessionInfo> {
    let core = core()?;
    let _ = core.take_paired_tv_server().await;
    let server = Arc::new(PairingServer::start(&core.runtime, "0.0.0.0:0").await?);
    let lan_ip = crate::storage::detect_lan_ip();
    let info = PairingSessionInfo {
        url: server.pairing_url(&lan_ip),
        pin: server.pin().to_string(),
        port: i32::from(server.port()),
    };
    core.set_pairing_server(Arc::clone(&server)).await;

    let core_bg = Arc::clone(&core);
    core.runtime.spawn(async move {
        if let Some(paired) = server.wait_for_config().await {
            core_bg.store_paired_tv_server(paired).await;
        }
        server.shutdown();
        core_bg.clear_pairing_server_if_same(&server).await;
    });

    Ok(info)
}

pub(crate) async fn stop_tv_pairing() -> CoreResult<()> {
    let core = core()?;
    core.clear_pairing_server().await;
    Ok(())
}

pub(crate) async fn take_paired_tv_server() -> CoreResult<Option<ServerConfig>> {
    let core = core()?;
    Ok(core.take_paired_tv_server().await)
}
