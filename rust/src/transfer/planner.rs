//! Deterministic, pure chunk planning.
//!
//! [`plan_chunks`] is a total, overflow-safe function: identical inputs always
//! yield identical chunk ranges without I/O or randomness.

/// One HTTP `Range: bytes=start-end` slice (inclusive on both ends).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChunkPlan {
    pub index: i32,
    pub start: i64,
    pub end: i64,
}

/// Splits `total_bytes` into at most `max_concurrency` evenly sized chunks using
/// overflow-safe `u64::div_ceil` arithmetic.
///
/// Returns an empty vector for non-positive sizes.
pub fn plan_chunks(total_bytes: i64, min_chunk_size: i64, max_concurrency: i32) -> Vec<ChunkPlan> {
    let Ok(total_u64) = u64::try_from(total_bytes) else {
        return Vec::new();
    };
    if total_u64 == 0 {
        return Vec::new();
    }
    let min_chunk = u64::try_from(min_chunk_size).unwrap_or(1).max(1);
    let max_conc = u64::try_from(max_concurrency).unwrap_or(1).max(1);
    let by_size = total_u64.div_ceil(min_chunk);
    let count = by_size.min(max_conc).max(1);
    let chunk_size = total_u64.div_ceil(count);

    let cap = usize::try_from(count).unwrap_or(16).min(1024);
    let mut plans = Vec::with_capacity(cap);
    let mut start = 0u64;
    let mut index = 0i32;
    while start < total_u64 {
        let end = start
            .saturating_add(chunk_size)
            .saturating_sub(1)
            .min(total_u64 - 1);
        let start_i64 = i64::try_from(start).unwrap_or(i64::MAX);
        let end_i64 = i64::try_from(end).unwrap_or(i64::MAX);
        plans.push(ChunkPlan {
            index,
            start: start_i64,
            end: end_i64,
        });
        if end == total_u64 - 1 {
            break;
        }
        start = end.saturating_add(1);
        index = index.saturating_add(1);
    }
    plans
}

#[cfg(test)]
mod tests {
    use super::*;

    fn total_covered(plans: &[ChunkPlan], total: i64) -> i64 {
        plans
            .iter()
            .map(|p| p.end - p.start + 1)
            .sum::<i64>()
            .min(total)
    }

    #[test]
    fn zero_bytes_yields_no_chunks() {
        assert!(plan_chunks(0, 1024, 4).is_empty());
        assert!(plan_chunks(-1, 1024, 4).is_empty());
        assert!(plan_chunks(i64::MIN, 1024, 4).is_empty());
    }

    #[test]
    fn single_byte_is_one_chunk() {
        let plans = plan_chunks(1, 1024, 4);
        assert_eq!(
            plans,
            vec![ChunkPlan {
                index: 0,
                start: 0,
                end: 0
            }]
        );
    }

    #[test]
    fn smaller_than_threshold_stays_single_chunk() {
        let plans = plan_chunks(1000, 1024, 8);
        assert_eq!(plans.len(), 1);
        assert_eq!(plans[0].start, 0);
        assert_eq!(plans[0].end, 999);
    }

    #[test]
    fn exactly_divisible_splits_evenly() {
        let plans = plan_chunks(4096, 1024, 4);
        assert_eq!(plans.len(), 4);
        assert_eq!(
            plans,
            vec![
                ChunkPlan {
                    index: 0,
                    start: 0,
                    end: 1023
                },
                ChunkPlan {
                    index: 1,
                    start: 1024,
                    end: 2047
                },
                ChunkPlan {
                    index: 2,
                    start: 2048,
                    end: 3071
                },
                ChunkPlan {
                    index: 3,
                    start: 3072,
                    end: 4095
                },
            ]
        );
        assert_eq!(total_covered(&plans, 4096), 4096);
    }

    #[test]
    fn non_divisible_puts_remainder_in_last_chunk() {
        let plans = plan_chunks(10, 3, 3);
        assert_eq!(plans.len(), 3);
        assert_eq!(
            plans[0],
            ChunkPlan {
                index: 0,
                start: 0,
                end: 3
            }
        );
        assert_eq!(
            plans[1],
            ChunkPlan {
                index: 1,
                start: 4,
                end: 7
            }
        );
        assert_eq!(
            plans[2],
            ChunkPlan {
                index: 2,
                start: 8,
                end: 9
            }
        );
        assert_eq!(total_covered(&plans, 10), 10);
    }

    #[test]
    fn concurrency_cap_is_respected() {
        let plans = plan_chunks(100_000, 1, 4);
        assert_eq!(plans.len(), 4);
        assert_eq!(total_covered(&plans, 100_000), 100_000);
    }

    #[test]
    fn min_chunk_size_limits_chunk_count() {
        let plans = plan_chunks(1000, 1000, 8);
        assert_eq!(plans.len(), 1);
        let plans = plan_chunks(1000, 400, 8);
        assert_eq!(plans.len(), 3, "ceil(1000/400) = 3 chunks");
    }

    #[test]
    fn non_positive_concurrency_still_returns_one_chunk() {
        for bad in [0, -1, i32::MIN] {
            let plans = plan_chunks(5000, 1024, bad);
            assert_eq!(plans.len(), 1, "concurrency {bad} must clamp to 1");
            assert_eq!(
                plans[0],
                ChunkPlan {
                    index: 0,
                    start: 0,
                    end: 4999
                }
            );
        }
    }

    #[test]
    fn non_positive_min_chunk_size_clamps_to_one() {
        let plans = plan_chunks(4, 0, 4);
        assert_eq!(plans.len(), 4);
        assert_eq!(
            plans[3],
            ChunkPlan {
                index: 3,
                start: 3,
                end: 3
            }
        );
        assert_eq!(total_covered(&plans, 4), 4);
    }

    #[test]
    fn chunks_are_contiguous_and_cover_everything() {
        for total in [1i64, 2, 7, 1023, 1024, 1025, 65_537, 1_000_000] {
            for concurrency in [1i32, 2, 4, 8, 16] {
                let plans = plan_chunks(total, 1024, concurrency);
                assert!(!plans.is_empty());
                assert_eq!(plans[0].start, 0, "total={total} conc={concurrency}");
                assert_eq!(
                    plans.last().expect("non-empty").end,
                    total - 1,
                    "total={total} conc={concurrency}"
                );
                for (i, plan) in plans.iter().enumerate() {
                    assert_eq!(plan.index, i32::try_from(i).unwrap());
                    assert!(plan.start <= plan.end);
                    if i > 0 {
                        assert_eq!(
                            plan.start,
                            plans[i - 1].end + 1,
                            "chunks must be contiguous (total={total} conc={concurrency})"
                        );
                    }
                }
                assert_eq!(total_covered(&plans, total), total);
            }
        }
    }

    #[test]
    fn handles_i64_max_without_overflow() {
        let plans = plan_chunks(i64::MAX, 2 * 1024 * 1024, 4);
        assert_eq!(plans.len(), 4);
        assert_eq!(plans[0].start, 0);
        assert_eq!(plans[3].end, i64::MAX - 1);
        for i in 1..plans.len() {
            assert_eq!(plans[i].start, plans[i - 1].end + 1);
        }
    }

    #[test]
    fn planning_is_deterministic() {
        let a = plan_chunks(987_654_321, 4096, 8);
        let b = plan_chunks(987_654_321, 4096, 8);
        assert_eq!(a, b);
    }
}
