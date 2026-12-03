//! Deterministic, pure chunk planning.
//!
//! [`plan_chunks`] is a total function: same inputs, same output, no I/O, no
//! randomness. Stage 2's concurrent Range downloader reuses it verbatim, which is
//! why it is covered by an exhaustive unit-test matrix already in Stage 1.

/// One HTTP `Range: bytes=start-end` slice (inclusive on both ends).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChunkPlan {
    pub index: i32,
    pub start: i64,
    pub end: i64,
}

/// Splits `total_bytes` into at most `max_concurrency` evenly sized chunks.
///
/// Returns an empty vector for non-positive sizes.
pub fn plan_chunks(total_bytes: i64, min_chunk_size: i64, max_concurrency: i32) -> Vec<ChunkPlan> {
    if total_bytes <= 0 {
        return Vec::new();
    }
    let min_chunk = min_chunk_size.max(1);
    let max_conc = max_concurrency.max(1) as i64;
    let by_size = (total_bytes + min_chunk - 1) / min_chunk;
    let count = by_size.min(max_conc).max(1);
    let chunk_size = (total_bytes + count - 1) / count;

    let mut plans = Vec::with_capacity(count as usize);
    let mut start = 0i64;
    let mut index = 0i32;
    while start < total_bytes {
        let end = (start + chunk_size - 1).min(total_bytes - 1);
        plans.push(ChunkPlan { index, start, end });
        start = end + 1;
        index += 1;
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
        // by_size = ceil(10/3) = 4, count = min(4, 3) = 3, chunk_size = ceil(10/3) = 4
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
                    assert_eq!(plan.index, i as i32);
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
    fn planning_is_deterministic() {
        let a = plan_chunks(987_654_321, 4096, 8);
        let b = plan_chunks(987_654_321, 4096, 8);
        assert_eq!(a, b);
    }
}
