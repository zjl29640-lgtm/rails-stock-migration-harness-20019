# Isolated Blind Model Trial Report

## Protocol

This trial ran an independent external AI model (`gpt-6.3-astra` via OpenAI Codex CLI `--json`) inside a physically isolated clean-room workspace containing only the starter source tree and task environment. Hidden tests, solutions, checkpoints, and audit files were absent during every model turn and were never shown or applied to the trial workspace.

## Measured Results

| Step | Stage | Model | Input / Output Tokens (API Metered) | Wall Time | Outcome |
| ---: | :--- | :--- | :--- | ---: | :--- |
| 1 | blind_model_attempt_M1 | gpt-6.3-astra | 19264 / 39 | 6.015 s | edited 0 file(s) |
| 2 | blind_model_attempt_M2 | gpt-6.3-astra | 18649 / 50 | 5.174 s | edited 0 file(s) |
| 3 | blind_model_attempt_M3 | gpt-6.3-astra | 20268 / 61 | 4.829 s | edited 0 file(s) |
| 4 | blind_model_attempt_M4 | gpt-6.3-astra | 20177 / 3470 | 73.669 s | edited 2 file(s) |
| 5 | blind_model_live_grading | gpt-6.3-astra (cumulative clean-room diff) | 0 / 0 | 25.129 s | exit 1;  Container v3live20019blind-verify-run-3f2263b99d11 Creating  |  Container v3live20019blind-verify-run-3f2263b99d11 Created |

## Calibration Summary

- Total API-metered tokens consumed: `78358` input tokens, `3620` output tokens.
- Distinct files modified autonomously by the blind model: `2` (`eval_logs/spdx_scan.py, src/health.py`).
- Complete unified diff preserved in `checks/model_trial_diff.patch` (`2007` bytes), verified clean with `git apply --check`.
- Final blind model live grading outcome: `exit 1` (`exit 1;  Container v3live20019blind-verify-run-3f2263b99d11 Creating  |  Container v3live20019blind-verify-run-3f2263b99d11 Created`).
