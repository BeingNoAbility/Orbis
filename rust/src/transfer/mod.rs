//! High-throughput transfer subsystem: chunk planning, AIMD 429 concurrency control,
//! shared token-bucket rate limiting, concurrent Range downloader, and streaming uploader.

pub mod aimd;
pub mod downloader;
pub mod limiter;
pub mod manager;
pub mod planner;
pub mod relay;
pub mod uploader;
