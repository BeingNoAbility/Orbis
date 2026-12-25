//! High-throughput transfer subsystem: chunk planning, AIMD 429 concurrency control,
//! shared token-bucket rate limiting, concurrent Range downloader, streaming uploader,
//! and cross-site streaming relay.

pub mod aimd;
pub mod context;
pub mod downloader;
pub mod limiter;
pub mod manager;
mod outcome;
pub mod planner;
pub mod relay;
pub mod uploader;
