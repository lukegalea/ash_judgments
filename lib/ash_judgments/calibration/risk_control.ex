# SPDX-FileCopyrightText: 2026 ash_judgments contributors <https://github.com/lukegalea/ash_judgments>
#
# SPDX-License-Identifier: LicenseRef-Individual-Use-1.0

defmodule AshJudgments.Calibration.RiskControl do
  @moduledoc """
  The conformal-risk-control arithmetic (the eval-sets design §3/§5) as
  pure functions — INTEROPERABLE with clinic-demo's
  `ClinicDemo.EvalSets.RiskControl`, the reference implementation of
  the same formulas: the min-n table, the tolerable-errors reading, the
  λ̂ quantile rule and the audit alarm. Same formulas, same worked
  examples; the golden tests assert agreement on the design's numbers.

  The bound being used. Conformal risk control for a monotone loss over
  selective auto-admission: the loss for calibration item i at threshold
  λ is `Lᵢ(λ) = 1` iff the model auto-admits i (score ≥ λ) **and** the
  gold label is not `supports`. The threshold is the fixed quantile rule

      λ̂ = inf { λ : ( Σᵢ Lᵢ(λ) + 1 ) / (n + 1) ≤ α }

  which — under exchangeability, monotone loss, the fixed rule (not a
  grid-search minimiser) and a marginal (not per-item) reading —
  guarantees `E[L(λ̂)] ≤ α`. To certify conditional error ≤ 2% at
  planning coverage ≥ 80%, set α = 0.8 × 2% = 0.016. Feasibility
  rearranges to `n ≥ (e + 1)/α − 1`.

  **The lower threshold** is the same rule with the loss reversed, over
  the same n and the same α. The loss for item i at λ is `Lᵢ(λ) = 1` iff
  the model would admit i as a no (score ≤ λ) **and** the gold label is
  `supports` (yes):

      λ̂_low = sup { λ : ( Σᵢ Lᵢ(λ) + 1 ) / (n + 1) ≤ α }

  taken over the observed scores, so it is the largest observed score
  that meets the budget (`threshold_low/2`), or nil when none does. The
  reversed loss is monotone the other way (it grows with λ), so the same
  guarantee holds for what the lower range admits. A table with both
  thresholds has three ranges: `score ≥ λ̂` admits yes, `score ≤ λ̂_low`
  is the family's low band, and the scores between go to review. The two
  only make a table when `λ̂_low < λ̂`; a model that separates the classes
  well can earn overlapping thresholds at a loose α, and
  `AshJudgments.Calibration.propose_band_table/3` refuses those.
  The clinic-demo reference implements only the upper rule.
  """

  @moduledoc since: "0.1.0"

  @doc """
  Smallest calibration n at which `e` observed wrong auto-admissions
  still meet budget `α`: `n ≥ (e + 1)/α − 1` (the design's worked table
  at α = 0.016: e 0→62, 1→124, 2→187, 3→249, 4→312).
  """
  def min_calibration_n(e, alpha) do
    ((e + 1) / alpha - 1) |> Float.ceil() |> trunc()
  end

  @doc """
  The most errors `e` a calibration run of `n` may show and still meet
  budget `α` (feasibility read the other way). nil when even zero
  errors exceed the budget.
  """
  def tolerable_errors(n, alpha) do
    case alpha * (n + 1) - 1 do
      bound when bound < 0 -> nil
      bound -> trunc(Float.floor(bound))
    end
  end

  @doc """
  The λ̂ quantile rule. `scored` is a list of `{score, gold_supports?}`;
  the loss is an error when `score ≥ λ` and the gold is not `supports`.
  Returns the smallest observed score λ with
  `(Σ Lᵢ(λ) + 1)/(n + 1) ≤ α`, or nil when no threshold meets the
  budget — including the zero-error case `1/(n + 1) > α` (the family
  cannot certify at this α at all: the bound doing its job).
  """
  def threshold(scored, alpha) do
    n = length(scored)

    scored
    |> Enum.map(&elem(&1, 0))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.find(fn lam ->
      errors = Enum.count(scored, fn {score, supports?} -> score >= lam and not supports? end)
      (errors + 1) / (n + 1) <= alpha
    end)
  end

  @doc """
  The lower threshold λ̂_low: the λ̂ rule with the loss reversed.
  `scored` is the same list of `{score, gold_supports?}`; the loss is an
  error when `score ≤ λ` and the gold IS `supports`. Returns the largest
  observed score λ with `(Σ Lᵢ(λ) + 1)/(n + 1) ≤ α`, or nil when no
  score meets the budget (as with `threshold/2`, including
  `1/(n + 1) > α`).

  Worked example, n = 7 and α = 0.125, so the budget allows no error
  (`(0 + 1)/8 = 0.125`):

      scored = [{0.95, true}, {0.9, true}, {0.8, false}, {0.6, true},
                {0.3, false}, {0.2, false}, {0.1, false}]

  At λ = 0.6 the yes at 0.6 would be admitted as a no (1 error, 2/8 =
  0.25 > α); at λ = 0.3 no yes scores at or below it (1/8 ≤ α). So
  `threshold_low(scored, 0.125) == 0.3`, and `threshold(scored, 0.125)
  == 0.9`: the table admits yes at 0.9 or above, no at 0.3 or below, and
  sends 0.6 and 0.8 to review.
  """
  def threshold_low(scored, alpha) do
    n = length(scored)

    scored
    |> Enum.map(&elem(&1, 0))
    |> Enum.uniq()
    |> Enum.sort(:desc)
    |> Enum.find(fn lam ->
      errors = Enum.count(scored, fn {score, supports?} -> score <= lam and supports? end)
      (errors + 1) / (n + 1) <= alpha
    end)
  end

  @doc """
  The coverage of a band table on its own calibration items: the share
  of `scored` it decides without review. That is every score at or above
  `threshold` and, when `threshold_low` is given, every score at or
  below it. nil when there are no items or no threshold.

      scored = [{0.95, true}, {0.9, true}, {0.6, true}, {0.2, false}]
      coverage(scored, 0.9, nil)   #=> 0.5
      coverage(scored, 0.9, 0.2)   #=> 0.75
  """
  @doc since: "0.3.4"
  def coverage([], _threshold, _threshold_low), do: nil
  def coverage(_scored, nil, _threshold_low), do: nil

  def coverage(scored, threshold, threshold_low) do
    decided =
      Enum.count(scored, fn {score, _supports?} ->
        score >= threshold or (threshold_low != nil and score <= threshold_low)
      end)

    decided / length(scored)
  end

  @doc """
  What a table with upper threshold `threshold` admits as yes from
  `scored`: `%{admitted_yes: m, admitted_yes_false: e, n_yes: p}`.

  - `admitted_yes` — the items scored at or above `threshold`;
  - `admitted_yes_false` — those whose gold is not `true`. A gold that is
    not a boolean is never read as a yes, so it counts here;
  - `n_yes` — the items in `scored` whose gold is `true`.

  The λ̂ rule budgets its errors over all n items. These counts are the
  admitted yeses alone, which is what `admitted_yes_risk_bound/3` reads.
  nil when `threshold` is nil.

      scored = [{0.95, true}, {0.9, true}, {0.8, false}, {0.6, true}, {0.2, false}]
      admitted_yes(scored, 0.8)
      #=> %{admitted_yes: 3, admitted_yes_false: 1, n_yes: 3}
  """
  @doc since: "0.3.4"
  def admitted_yes(_scored, nil), do: nil

  def admitted_yes(scored, threshold) do
    admitted = Enum.filter(scored, fn {score, _supports?} -> score >= threshold end)

    %{
      admitted_yes: length(admitted),
      admitted_yes_false: Enum.count(admitted, fn {_score, supports?} -> supports? != true end),
      n_yes: Enum.count(scored, fn {_score, supports?} -> supports? == true end)
    }
  end

  @doc """
  The upper confidence bound on the share of admitted yeses that are
  false: the one-sided Clopper–Pearson bound at `level` (default 0.05,
  the audit alarm's level) for `false_admits` errors in `admitted`
  admitted yeses. It is the largest share `p` with
  `P(Binomial(admitted, p) ≤ false_admits) ≥ level`, found by bisection
  over the exact binomial tail, so it is deterministic.

  The λ̂ rule spends one budget of errors over every item. A question with
  few yeses can spend that budget on its negatives and still meet it, and
  then most of what the table admits as yes is false. This bound reads the
  admitted yeses alone. Worked numbers at level 0.05 (rounded):

      admitted_yes_risk_bound(0, 29)    #=> 0.0982
      admitted_yes_risk_bound(10, 483)  #=> 0.0349
      admitted_yes_risk_bound(10, 23)   #=> 0.6246

  1.0 when every admitted yes is false. nil when nothing is admitted, or
  when the counts are not integers with `0 ≤ false_admits ≤ admitted`:
  no count, no bound.
  """
  @doc since: "0.3.4"
  def admitted_yes_risk_bound(false_admits, admitted, level \\ 0.05)

  def admitted_yes_risk_bound(false_admits, admitted, level)
      when is_integer(false_admits) and is_integer(admitted) and admitted > 0 and
             false_admits >= 0 and false_admits <= admitted and is_number(level) and level > 0 and
             level < 1 do
    if false_admits == admitted do
      1.0
    else
      bisect_upper(false_admits, admitted, level, false_admits / admitted, 1.0, 0)
    end
  end

  def admitted_yes_risk_bound(_false_admits, _admitted, _level), do: nil

  @doc """
  The fewest admitted yeses at which zero false admits still meets
  `bound` at `level`: the smallest m with `1 − level^(1/m) ≤ bound`,
  that is `m ≥ ln(level)/ln(1 − bound)`. Below it no table can meet the
  bound whatever it admits, so it is the floor a family's yes class must
  clear (`FamilyConfig`'s `min_n_yes` default). At bound 0.1 and level
  0.05 it is 29. 0 when `bound` is 1 or more (no bound).
  """
  @doc since: "0.3.4"
  def min_admitted_yes(bound, level \\ 0.05)

  def min_admitted_yes(bound, _level) when bound >= 1, do: 0

  def min_admitted_yes(bound, level) when bound > 0 and level > 0 and level < 1 do
    m = (:math.log(level) / :math.log(1 - bound)) |> Float.ceil() |> trunc() |> max(1)

    # Float rounding can put the ceiling one off either side of an exact
    # boundary; the bound itself decides.
    cond do
      m > 1 and admitted_yes_risk_bound(0, m - 1, level) <= bound -> m - 1
      admitted_yes_risk_bound(0, m, level) <= bound -> m
      true -> m + 1
    end
  end

  # 60 halvings put the bound well inside a float's precision on [0, 1].
  @bisections 60

  defp bisect_upper(_e, _m, _level, _lo, hi, @bisections), do: hi

  defp bisect_upper(e, m, level, lo, hi, step) do
    mid = (lo + hi) / 2

    if binomial_le(m, e, mid) > level do
      bisect_upper(e, m, level, mid, hi, step + 1)
    else
      bisect_upper(e, m, level, lo, mid, step + 1)
    end
  end

  # P(Binomial(m, p) ≤ k), summed in log space so a large m neither
  # overflows the binomial coefficient nor underflows (1 − p)^m.
  defp binomial_le(_m, _k, p) when p <= 0.0, do: 1.0
  defp binomial_le(m, k, _p) when k >= m, do: 1.0
  defp binomial_le(_m, _k, p) when p >= 1.0, do: 0.0

  defp binomial_le(m, k, p) do
    log_odds = :math.log(p) - :math.log(1.0 - p)
    first = m * :math.log(1.0 - p)

    log_terms =
      Enum.scan(1..k//1, first, fn i, log_term ->
        log_term + :math.log((m - i + 1) / i) + log_odds
      end)

    log_terms = [first | log_terms]
    top = Enum.max(log_terms)
    total = top + :math.log(Enum.sum(Enum.map(log_terms, &:math.exp(&1 - top))))
    min(:math.exp(total), 1.0)
  end

  @doc """
  The audit alarm (design §5): the smallest `k` with
  `P(Binomial(m, α₀) ≥ k) ≤ level` (default 0.05). At m = 200, α₀ = 0.02
  this is 8 — the design's window rule.
  """
  def alarm_threshold(m, alpha0, level \\ 0.05)

  def alarm_threshold(m, alpha0, level) when m > 0 and alpha0 > 0 do
    1..m
    |> Enum.find(fn k -> binomial_ge(m, k, alpha0) <= level end)
  end

  def alarm_threshold(_m, _alpha0, _level), do: nil

  @doc "Exact-ish upper tail `P(Binomial(m, p) ≥ k)` by direct summation."
  def binomial_ge(m, k, p) when k <= m do
    Enum.reduce(k..m//1, 0.0, fn i, acc -> acc + binomial_term(m, i, p) end)
  end

  def binomial_ge(_m, _k, _p), do: 0.0

  defp binomial_term(m, i, p) do
    choose(m, i) * :math.pow(p, i) * :math.pow(1.0 - p, m - i)
  end

  defp choose(_n, r) when r <= 0, do: if(r == 0, do: 1, else: 0)

  defp choose(n, r) do
    r = min(r, n - r)

    Enum.reduce(1..r//1, 1, fn i, acc -> div(acc * (n - r + i), i) end)
  end
end
