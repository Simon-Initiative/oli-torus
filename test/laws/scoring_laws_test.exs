defmodule Oli.Delivery.Attempts.ScoringLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Oli.Delivery.Attempts.Scoring
  alias Oli.Delivery.Evaluation.Result

  @average 1
  @best 2
  @most_recent 3
  @total 4

  laws "C0 integer total" do
    # Attempts are maps, so p.score never reports a non-map.
    cutoff(&:elixir_erl_pass.no_parens_remote/2)

    # The "total" clause never reaches the "most_recent" sort by date.
    cutoff(&Enum.sort_by/3)
    cutoff(&DateTime.compare/2)

    # Only lists are enumerated, so no other Enumerable implementation is reached.
    cutoff(&Enumerable.DBConnection.PrepareStream.reduce/3)
    cutoff(&Enumerable.DBConnection.Stream.reduce/3)
    cutoff(&Enumerable.Date.Range.reduce/3)
    cutoff(&Enumerable.Ecto.Adapters.SQL.Stream.reduce/3)
    cutoff(&Enumerable.File.Stream.reduce/3)
    cutoff(&Enumerable.Floki.HTMLTree.reduce/3)
    cutoff(&Enumerable.Function.reduce/3)
    cutoff(&Enumerable.GenEvent.Stream.reduce/3)
    cutoff(&Enumerable.HashDict.reduce/3)
    cutoff(&Enumerable.HashSet.reduce/3)
    cutoff(&Enumerable.IO.Stream.reduce/3)
    cutoff(&Enumerable.Jason.OrderedObject.reduce/3)
    cutoff(&Enumerable.LazyHTML.reduce/3)
    cutoff(&Enumerable.Map.reduce/3)
    cutoff(&Enumerable.MapSet.reduce/3)
    cutoff(&Enumerable.Phoenix.LiveView.LiveStream.reduce/3)
    cutoff(&Enumerable.Postgrex.Stream.reduce/3)
    cutoff(&Enumerable.Range.reduce/3)
    cutoff(&Enumerable.Req.Response.Async.reduce/3)
    cutoff(&Enumerable.Stream.reduce/3)
    cutoff(&Enumerable.Table.Mapper.reduce/3)
    cutoff(&Enumerable.Table.Zipper.reduce/3)
    cutoff(&Enumerable.Timex.Interval.reduce/3)
    cutoff(&Enum.map_range/4)
    cutoff(&Enum.reduce_range/5)

    # calculate_score/2 calls itself: an id becomes a strategy name, and an
    # unknown strategy becomes "average". Lean cannot infer a measure for that.
    termination_suffix(&Scoring.calculate_score/2, ~LEAN"partial_fixpoint")

    law(integer_total_adds_scores_and_out_ofs(items),
      requires: integer_attempts?(items),
      expects:
        Scoring.calculate_score("total", items) ==
          %Result{score: sum_scores(items), out_of: sum_out_ofs(items)},
      proof: ~LEAN"""
      have split (m o s : Lynx.Term)
          (keys : Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] m = [o, s]) :
          Lynx.Term.getMapKeys [Lynx.Term.atom "score"] m = [s] ∧
            Lynx.Term.getMapKeys [Lynx.Term.atom "out_of"] m = [o] := by
        cases m <;> simp [Lynx.Term.getMapKeys] at keys ⊢
        rename_i entries
        revert keys
        cases Option.map Prod.snd (List.find? (fun entry => decide (Lynx.Term.compareExact
            (Lynx.Term.fuel (Lynx.Term.atom "out_of") entry.1) (Lynx.Term.atom "out_of") entry.1 =
              Ordering.eq)) entries) <;>
          cases Option.map Prod.snd (List.find? (fun entry => decide (Lynx.Term.compareExact
            (Lynx.Term.fuel (Lynx.Term.atom "score") entry.1) (Lynx.Term.atom "score") entry.1 =
              Ordering.eq)) entries) <;>
          simp <;> intro outOf score <;> exact ⟨score, outOf⟩
      have fold : ∀ input : Lynx.Term, «integer_attempts?/1» input = .ok Lynx.Term.true →
          Erlang.erlang.«is_list/1» input = .ok Lynx.Term.true ∧
          ∃ s o : Int, «sum_scores/1» input = .ok (.integer s) ∧
            «sum_out_ofs/1» input = .ok (.integer o) ∧
            ∀ (depth : Nat) (a b : Int),
              Elixir.Enum.«-reduce/3-lists^foldl/2-/3»
                  (Lynx.Dispatcher.ofTable Erlang.program.fun_table depth) input
                  (.tuple #[.integer a, .integer b])
                  (.function false "Elixir.Oli.Delivery.Attempts.Scoring"
                    "-calculate_score/2-fun-5-" 2 #[]) =
                .ok (.tuple #[.integer (a + s), .integer (b + o)]) := by
        intro input
        induction input with
        | nil =>
          intro _
          refine ⟨rfl, 0, 0, by simp [«sum_scores/1»], by simp [«sum_out_ofs/1»], ?_⟩
          intro depth a b
          simp [Elixir.Enum.«-reduce/3-lists^foldl/2-/3», Erlang.erlang.«is_function/2»]
        | cons head tail _ ih =>
          intro valid
          rcases keys : Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] head with
            _ | ⟨o, _ | ⟨s, _ | ⟨extra, rest⟩⟩⟩
          all_goals simp [«integer_attempts?/1», keys] at valid
          cases s <;> simp [Erlang.erlang.«is_integer/1»] at valid
          cases o <;> simp at valid
          rename_i si oi
          obtain ⟨_, ts, tos, tailScores, tailOutOfs, tailFold⟩ := ih valid
          obtain ⟨scoreKey, outOfKey⟩ := split head (.integer oi) (.integer si) keys
          refine ⟨rfl, si + ts, oi + tos, ?_, ?_, ?_⟩
          · simp [«sum_scores/1», scoreKey, tailScores]
          · simp [«sum_out_ofs/1», outOfKey, tailOutOfs]
          · intro depth a b
            simp [Elixir.Enum.«-reduce/3-lists^foldl/2-/3»,
              Elixir.Oli.Delivery.Attempts.Scoring.«-calculate_score/2-fun-5-/2»,
              scoreKey, outOfKey, tailFold, Int.add_assoc]
        | _ => intro valid; simp [«integer_attempts?/1»] at valid
      have valid : «integer_attempts?/1» items = .ok Lynx.Term.true := by
        simpa [«integer_total_adds_scores_and_out_ofs:requires/1»] using requires
      obtain ⟨isList, s, o, scores, outOfs, folds⟩ := fold items valid
      refine ⟨0, fun depth _ => ?_⟩
      simp only [Lynx.apply_eq, «integer_total_adds_scores_and_out_ofs:ensures/1»]
      rw [Elixir.Oli.Delivery.Attempts.Scoring.«calculate_score/2».eq_def]
      simp [Erlang.erlang.«is_number/1», Elixir.Enum.«reduce/3», isList, folds, scores, outOfs]
      """
    )
  end

  laws "T total" do
    # Attempts are maps, so p.score never reports a non-map.
    cutoff(&:elixir_erl_pass.no_parens_remote/2)

    # The "total" clause never reaches the "most_recent" sort by date.
    cutoff(&Enum.sort_by/3)
    cutoff(&DateTime.compare/2)

    # Only lists are enumerated, so no other Enumerable implementation is reached.
    cutoff(&Enumerable.DBConnection.PrepareStream.reduce/3)
    cutoff(&Enumerable.DBConnection.Stream.reduce/3)
    cutoff(&Enumerable.Date.Range.reduce/3)
    cutoff(&Enumerable.Ecto.Adapters.SQL.Stream.reduce/3)
    cutoff(&Enumerable.File.Stream.reduce/3)
    cutoff(&Enumerable.Floki.HTMLTree.reduce/3)
    cutoff(&Enumerable.Function.reduce/3)
    cutoff(&Enumerable.GenEvent.Stream.reduce/3)
    cutoff(&Enumerable.HashDict.reduce/3)
    cutoff(&Enumerable.HashSet.reduce/3)
    cutoff(&Enumerable.IO.Stream.reduce/3)
    cutoff(&Enumerable.Jason.OrderedObject.reduce/3)
    cutoff(&Enumerable.LazyHTML.reduce/3)
    cutoff(&Enumerable.Map.reduce/3)
    cutoff(&Enumerable.MapSet.reduce/3)
    cutoff(&Enumerable.Phoenix.LiveView.LiveStream.reduce/3)
    cutoff(&Enumerable.Postgrex.Stream.reduce/3)
    cutoff(&Enumerable.Range.reduce/3)
    cutoff(&Enumerable.Req.Response.Async.reduce/3)
    cutoff(&Enumerable.Stream.reduce/3)
    cutoff(&Enumerable.Table.Mapper.reduce/3)
    cutoff(&Enumerable.Table.Zipper.reduce/3)
    cutoff(&Enumerable.Timex.Interval.reduce/3)
    cutoff(&Enum.map_range/4)
    cutoff(&Enum.reduce_range/5)

    # calculate_score/2 calls itself: an id becomes a strategy name, and an
    # unknown strategy becomes "average". Lean cannot infer a measure for that.
    termination_suffix(&Scoring.calculate_score/2, ~LEAN"partial_fixpoint")

    law(total_strategy_adds_points_left_to_right(items),
      requires: numeric_attempts?(items) and finite_totals?(items),
      expects:
        Scoring.calculate_score(@total, items) ==
          %Result{score: add_left(items, :score, 0), out_of: add_left(items, :out_of, 0)},
      proof: ~LEAN"""
      have split (m o s : Lynx.Term)
          (keys : Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] m = [o, s]) :
          Lynx.Term.getMapKeys [Lynx.Term.atom "score"] m = [s] ∧
            Lynx.Term.getMapKeys [Lynx.Term.atom "out_of"] m = [o] := by
        cases m <;> simp [Lynx.Term.getMapKeys] at keys ⊢
        rename_i entries
        revert keys
        cases Option.map Prod.snd (List.find? (fun entry => decide (Lynx.Term.compareExact
            (Lynx.Term.fuel (Lynx.Term.atom "out_of") entry.1) (Lynx.Term.atom "out_of") entry.1 =
              Ordering.eq)) entries) <;>
          cases Option.map Prod.snd (List.find? (fun entry => decide (Lynx.Term.compareExact
            (Lynx.Term.fuel (Lynx.Term.atom "score") entry.1) (Lynx.Term.atom "score") entry.1 =
              Ordering.eq)) entries) <;>
          simp <;> intro outOf score <;> exact ⟨score, outOf⟩
      have putKeys (entries : List (Lynx.Term × Lynx.Term)) (score outOf : Lynx.Term) :
          Lynx.Term.getMapKeys [Lynx.Term.atom "score"]
              (.map ((Lynx.Term.atom "out_of", outOf) :: (Lynx.Term.atom "score", score) :: entries)) =
            [score] ∧
          Lynx.Term.getMapKeys [Lynx.Term.atom "out_of"]
              (.map ((Lynx.Term.atom "out_of", outOf) :: (Lynx.Term.atom "score", score) :: entries)) =
            [outOf] := by
        simp [Lynx.Term.getMapKeys]
      have nullable (value : Lynx.Term) (ok : «nullable_number?/1» value = .ok Lynx.Term.true) :
          value = .atom "nil" ∨ Erlang.erlang.«is_number/1» value = .ok Lynx.Term.true := by
        cases value <;> simp [«nullable_number?/1», Erlang.erlang.«is_number/1»] at ok ⊢
        split at ok <;> simp_all [Erlang.erlang.«is_number/1»]
      have numberFacts (value : Lynx.Term)
          (number : Erlang.erlang.«is_number/1» value = .ok Lynx.Term.true) :
          «points/1» value = .ok value ∧
            Erlang.erlang.«==/2» value (Lynx.Term.atom "nil") = .ok (Lynx.Term.atom "false") := by
        cases value <;> simp [Erlang.erlang.«is_number/1»] at number <;>
          simp [«points/1», Erlang.erlang.«==/2»]
      have translated (attempt score outOf : Lynx.Term)
          (keys : Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] attempt =
            [outOf, score])
          (scoreOk : «nullable_number?/1» score = .ok Lynx.Term.true)
          (outOfOk : «nullable_number?/1» outOf = .ok Lynx.Term.true) :
          ∃ scorePoints outOfPoints entries,
            «points/1» score = .ok scorePoints ∧ «points/1» outOf = .ok outOfPoints ∧
            Erlang.erlang.«is_number/1» outOfPoints = .ok Lynx.Term.true ∧
            Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1» attempt =
              .ok (.map ((Lynx.Term.atom "out_of", outOfPoints) ::
                (Lynx.Term.atom "score", scorePoints) :: entries)) := by
        obtain ⟨scoreKey, outOfKey⟩ := split attempt outOf score keys
        cases attempt
        all_goals try (simp [Lynx.Term.getMapKeys] at scoreKey; done)
        rename_i entries
        rcases nullable score scoreOk with rfl | scoreNumber <;>
          rcases nullable outOf outOfOk with rfl | outOfNumber
        · refine ⟨.integer 0, .integer 0, entries, by simp [«points/1»], by simp [«points/1»],
            by simp [Erlang.erlang.«is_number/1»], ?_⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1», scoreKey,
            outOfKey, Erlang.maps.«put/3», Erlang.erlang.«is_map/1»]
        · obtain ⟨outOfPoints, outOfNil⟩ := numberFacts outOf outOfNumber
          refine ⟨.integer 0, outOf, entries, by simp [«points/1»], outOfPoints, outOfNumber, ?_⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1», scoreKey,
            outOfKey, outOfNil, Erlang.maps.«put/3», Erlang.erlang.«is_map/1»]
        · obtain ⟨scorePoints, scoreNil⟩ := numberFacts score scoreNumber
          refine ⟨score, .integer 0, entries, scorePoints, by simp [«points/1»],
            by simp [Erlang.erlang.«is_number/1»], ?_⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1», scoreKey,
            outOfKey, scoreNil, Erlang.maps.«put/3», Erlang.erlang.«is_map/1»]
        · obtain ⟨scorePoints, scoreNil⟩ := numberFacts score scoreNumber
          obtain ⟨outOfPoints, outOfNil⟩ := numberFacts outOf outOfNumber
          refine ⟨score, outOf, entries, scorePoints, outOfPoints, outOfNumber, ?_⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1», scoreKey,
            outOfKey, scoreNil, outOfNil, Erlang.maps.«put/3», Erlang.erlang.«is_map/1»]
      have mapGet (m key value : Lynx.Term)
          (found : Lynx.Term.getMapKeys [key] m = [value]) :
          Erlang.erlang.«map_get/2» key m = .ok value := by
        cases m <;> simp [Lynx.Term.getMapKeys] at found
        rename_i entries
        revert found
        simp only [Erlang.erlang.«map_get/2», Lynx.Term.equalExact_eq_decide]
        cases List.find? (fun entry => decide (Lynx.Term.compareExact
            (Lynx.Term.fuel key entry.1) key entry.1 = Ordering.eq)) entries <;>
          simp <;> intro same <;> simp [same]
      have fold : ∀ input : Lynx.Term, «numeric_attempts?/1» input = .ok Lynx.Term.true →
          Erlang.erlang.«is_list/1» input = .ok Lynx.Term.true ∧
          ∃ output : Lynx.Term,
            (∀ depth, Elixir.Enum.«-map/2-lists^map/1-/2»
                (Lynx.Dispatcher.ofTable Erlang.program.fun_table depth) input
                (.function false "Elixir.Oli.Delivery.Attempts.Scoring"
                  "-translate_nils/1-fun-0-" 1 #[]) =
              .ok output) ∧
            Erlang.erlang.«is_list/1» output = .ok Lynx.Term.true ∧
            ∀ (depth : Nat) (score outOf scoreSum outOfSum : Lynx.Term),
              «add_left/3» input (.atom "score") score = .ok scoreSum →
              «add_left/3» input (.atom "out_of") outOf = .ok outOfSum →
              Elixir.Enum.«-reduce/3-lists^foldl/2-/3»
                  (Lynx.Dispatcher.ofTable Erlang.program.fun_table depth) output
                  (.tuple #[score, outOf])
                  (.function false "Elixir.Oli.Delivery.Attempts.Scoring"
                    "-calculate_score/2-fun-5-" 2 #[]) =
                .ok (.tuple #[scoreSum, outOfSum]) := by
        intro input
        induction input with
        | nil =>
          intro _
          refine ⟨rfl, .nil, fun depth => by
            simp [Elixir.Enum.«-map/2-lists^map/1-/2», Erlang.erlang.«is_function/2»], rfl, ?_⟩
          intro depth score outOf scoreSum outOfSum scoreAdded outOfAdded
          simp [«add_left/3»] at scoreAdded outOfAdded
          simp [Elixir.Enum.«-reduce/3-lists^foldl/2-/3», Erlang.erlang.«is_function/2»,
            scoreAdded, outOfAdded]
        | cons head tail _ ih =>
          intro valid
          rcases keys : Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] head with
            _ | ⟨outOf, _ | ⟨score, _ | ⟨extra, rest⟩⟩⟩
          all_goals simp [«numeric_attempts?/1», keys] at valid
          obtain ⟨⟨scoreOk, outOfOk⟩, tailOk⟩ := valid
          obtain ⟨_, output, mapped, outputList, folded⟩ := ih tailOk
          obtain ⟨scorePoints, outOfPoints, entries, scorePts, outOfPts, _, translatedOk⟩ :=
            translated head score outOf keys scoreOk outOfOk
          obtain ⟨scoreKey', outOfKey'⟩ := putKeys entries scorePoints outOfPoints
          obtain ⟨scoreKey, outOfKey⟩ := split head outOf score keys
          refine ⟨rfl, .cons (.map ((Lynx.Term.atom "out_of", outOfPoints) ::
            (Lynx.Term.atom "score", scorePoints) :: entries)) output, ?_, rfl, ?_⟩
          · intro depth
            simp [Elixir.Enum.«-map/2-lists^map/1-/2», translatedOk, mapped]
          · intro depth scoreAcc outOfAcc scoreSum outOfSum scoreAdded outOfAdded
            simp [«add_left/3», mapGet head _ _ scoreKey, mapGet head _ _ outOfKey, scorePts,
              outOfPts] at scoreAdded outOfAdded
            rcases scorePlus : Erlang.erlang.«+/2» scoreAcc scorePoints with exception | scoreNext
            · simp [scorePlus] at scoreAdded
            rcases outOfPlus : Erlang.erlang.«+/2» outOfAcc outOfPoints with exception | outOfNext
            · simp [outOfPlus] at outOfAdded
            simp [scorePlus] at scoreAdded
            simp [outOfPlus] at outOfAdded
            simp [Elixir.Enum.«-reduce/3-lists^foldl/2-/3»,
              Elixir.Oli.Delivery.Attempts.Scoring.«-calculate_score/2-fun-5-/2»,
              scoreKey', outOfKey', scorePlus, outOfPlus,
              folded depth scoreNext outOfNext scoreSum outOfSum scoreAdded outOfAdded]
        | _ => intro valid; simp [«numeric_attempts?/1»] at valid
      have req := requires
      simp [«total_strategy_adds_points_left_to_right:requires/1», «finite_totals?/1»] at req
      obtain ⟨numeric, totalsOk⟩ := req
      rcases scoreIs : «add_left/3» items (.atom "score") (.integer 0) with exception | scoreSum
      · simp [scoreIs] at totalsOk
      rcases outOfIs : «add_left/3» items (.atom "out_of") (.integer 0) with exception | outOfSum
      · simp [scoreIs, outOfIs] at totalsOk
      obtain ⟨itemsList, output, mapped, outputList, folded⟩ := fold items numeric
      have strategy : Elixir.Oli.Resources.ScoringStrategy.«get_type_by_id/1» (.integer 4) =
          .ok (.bitstring ⟨#[116, 111, 116, 97, 108]⟩ 0 (by decide)) := by
        rfl
      refine ⟨0, fun depth _ => ?_⟩
      simp only [Lynx.apply_eq, «total_strategy_adds_points_left_to_right:ensures/1»]
      rw [Elixir.Oli.Delivery.Attempts.Scoring.«calculate_score/2».eq_def]
      simp [Erlang.erlang.«is_number/1», strategy,
        Elixir.Oli.Delivery.Attempts.Scoring.«translate_nils/1», Elixir.Enum.«map/2», itemsList,
        mapped]
      rw [Elixir.Oli.Delivery.Attempts.Scoring.«calculate_score/2».eq_def]
      simp [Erlang.erlang.«is_number/1», Elixir.Enum.«reduce/3», outputList,
        folded depth _ _ _ _ scoreIs outOfIs, scoreIs, outOfIs]
      """
    )
  end

  laws "Av average" do
    # Attempts are maps, so p.score never reports a non-map.
    cutoff(&:elixir_erl_pass.no_parens_remote/2)

    # The "average" clause never reaches the "most_recent" sort by date.
    cutoff(&Enum.sort_by/3)
    cutoff(&DateTime.compare/2)

    # Only lists are enumerated, so no other Enumerable implementation is reached.
    cutoff(&Enumerable.DBConnection.PrepareStream.reduce/3)
    cutoff(&Enumerable.DBConnection.Stream.reduce/3)
    cutoff(&Enumerable.Date.Range.reduce/3)
    cutoff(&Enumerable.Ecto.Adapters.SQL.Stream.reduce/3)
    cutoff(&Enumerable.File.Stream.reduce/3)
    cutoff(&Enumerable.Floki.HTMLTree.reduce/3)
    cutoff(&Enumerable.Function.reduce/3)
    cutoff(&Enumerable.GenEvent.Stream.reduce/3)
    cutoff(&Enumerable.HashDict.reduce/3)
    cutoff(&Enumerable.HashSet.reduce/3)
    cutoff(&Enumerable.IO.Stream.reduce/3)
    cutoff(&Enumerable.Jason.OrderedObject.reduce/3)
    cutoff(&Enumerable.LazyHTML.reduce/3)
    cutoff(&Enumerable.Map.reduce/3)
    cutoff(&Enumerable.MapSet.reduce/3)
    cutoff(&Enumerable.Phoenix.LiveView.LiveStream.reduce/3)
    cutoff(&Enumerable.Postgrex.Stream.reduce/3)
    cutoff(&Enumerable.Range.reduce/3)
    cutoff(&Enumerable.Req.Response.Async.reduce/3)
    cutoff(&Enumerable.Stream.reduce/3)
    cutoff(&Enumerable.Table.Mapper.reduce/3)
    cutoff(&Enumerable.Table.Zipper.reduce/3)
    cutoff(&Enumerable.Timex.Interval.reduce/3)
    cutoff(&Enum.map_range/4)
    cutoff(&Enum.reduce_range/5)

    # calculate_score/2 calls itself: an id becomes a strategy name, and an
    # unknown strategy becomes "average". Lean cannot infer a measure for that.
    termination_suffix(&Scoring.calculate_score/2, ~LEAN"partial_fixpoint")

    law(average_strategy_scales_the_mean_percentage_to_the_largest_out_of(items),
      requires: items != [] and numeric_attempts?(items) and is_float(average_score(items)),
      expects:
        Scoring.calculate_score(@average, items) ==
          %Result{score: average_score(items), out_of: largest_out_of(items, 0)},
      proof: ~LEAN"""
      have split (m o s : Lynx.Term)
          (keys : Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] m = [o, s]) :
          Lynx.Term.getMapKeys [Lynx.Term.atom "score"] m = [s] ∧
            Lynx.Term.getMapKeys [Lynx.Term.atom "out_of"] m = [o] := by
        cases m <;> simp [Lynx.Term.getMapKeys] at keys ⊢
        rename_i entries
        revert keys
        cases Option.map Prod.snd (List.find? (fun entry => decide (Lynx.Term.compareExact
            (Lynx.Term.fuel (Lynx.Term.atom "out_of") entry.1) (Lynx.Term.atom "out_of") entry.1 =
              Ordering.eq)) entries) <;>
          cases Option.map Prod.snd (List.find? (fun entry => decide (Lynx.Term.compareExact
            (Lynx.Term.fuel (Lynx.Term.atom "score") entry.1) (Lynx.Term.atom "score") entry.1 =
              Ordering.eq)) entries) <;>
          simp <;> intro outOf score <;> exact ⟨score, outOf⟩
      have pct (score outOf : Lynx.Term)
          (number : Erlang.erlang.«is_number/1» outOf = .ok Lynx.Term.true) :
          Elixir.Oli.Delivery.Attempts.Scoring.«safe_percentage/2» score outOf =
            «percentage/2» score outOf := by
        cases outOf <;> simp [Erlang.erlang.«is_number/1»] at number
        · rename_i n
          by_cases zero : n = 0 <;>
            simp [Elixir.Oli.Delivery.Attempts.Scoring.«safe_percentage/2», «percentage/2»,
              Lynx.Term.isMember, zero]
        · rename_i f
          rcases f with ⟨negative, exponent, fraction⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«safe_percentage/2», «percentage/2»,
            Lynx.Term.isMember, Erlang.erlang.«==/2», Lynx.Term.FiniteFloat.toRat_eq_zero]
          by_cases zeroExponent : exponent = 0 <;> by_cases zeroFraction : fraction = 0 <;>
            simp [zeroExponent, zeroFraction]
          all_goals (cases negative <;> simp)
      have putKeys (entries : List (Lynx.Term × Lynx.Term)) (score outOf : Lynx.Term) :
          Lynx.Term.getMapKeys [Lynx.Term.atom "score"]
              (.map ((Lynx.Term.atom "out_of", outOf) :: (Lynx.Term.atom "score", score) :: entries)) =
            [score] ∧
          Lynx.Term.getMapKeys [Lynx.Term.atom "out_of"]
              (.map ((Lynx.Term.atom "out_of", outOf) :: (Lynx.Term.atom "score", score) :: entries)) =
            [outOf] := by
        simp [Lynx.Term.getMapKeys]
      have nullable (value : Lynx.Term) (ok : «nullable_number?/1» value = .ok Lynx.Term.true) :
          value = .atom "nil" ∨ Erlang.erlang.«is_number/1» value = .ok Lynx.Term.true := by
        cases value <;> simp [«nullable_number?/1», Erlang.erlang.«is_number/1»] at ok ⊢
        split at ok <;> simp_all [Erlang.erlang.«is_number/1»]
      have numberFacts (value : Lynx.Term)
          (number : Erlang.erlang.«is_number/1» value = .ok Lynx.Term.true) :
          «points/1» value = .ok value ∧
            Erlang.erlang.«==/2» value (Lynx.Term.atom "nil") = .ok (Lynx.Term.atom "false") := by
        cases value <;> simp [Erlang.erlang.«is_number/1»] at number <;>
          simp [«points/1», Erlang.erlang.«==/2»]
      have translated (attempt score outOf : Lynx.Term)
          (keys : Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] attempt =
            [outOf, score])
          (scoreOk : «nullable_number?/1» score = .ok Lynx.Term.true)
          (outOfOk : «nullable_number?/1» outOf = .ok Lynx.Term.true) :
          ∃ scorePoints outOfPoints entries,
            «points/1» score = .ok scorePoints ∧ «points/1» outOf = .ok outOfPoints ∧
            Erlang.erlang.«is_number/1» outOfPoints = .ok Lynx.Term.true ∧
            Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1» attempt =
              .ok (.map ((Lynx.Term.atom "out_of", outOfPoints) ::
                (Lynx.Term.atom "score", scorePoints) :: entries)) := by
        obtain ⟨scoreKey, outOfKey⟩ := split attempt outOf score keys
        cases attempt
        all_goals try (simp [Lynx.Term.getMapKeys] at scoreKey; done)
        rename_i entries
        rcases nullable score scoreOk with rfl | scoreNumber <;>
          rcases nullable outOf outOfOk with rfl | outOfNumber
        · refine ⟨.integer 0, .integer 0, entries, by simp [«points/1»], by simp [«points/1»],
            by simp [Erlang.erlang.«is_number/1»], ?_⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1», scoreKey,
            outOfKey, Erlang.maps.«put/3», Erlang.erlang.«is_map/1»]
        · obtain ⟨outOfPoints, outOfNil⟩ := numberFacts outOf outOfNumber
          refine ⟨.integer 0, outOf, entries, by simp [«points/1»], outOfPoints, outOfNumber, ?_⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1», scoreKey,
            outOfKey, outOfNil, Erlang.maps.«put/3», Erlang.erlang.«is_map/1»]
        · obtain ⟨scorePoints, scoreNil⟩ := numberFacts score scoreNumber
          refine ⟨score, .integer 0, entries, scorePoints, by simp [«points/1»],
            by simp [Erlang.erlang.«is_number/1»], ?_⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1», scoreKey,
            outOfKey, scoreNil, Erlang.maps.«put/3», Erlang.erlang.«is_map/1»]
        · obtain ⟨scorePoints, scoreNil⟩ := numberFacts score scoreNumber
          obtain ⟨outOfPoints, outOfNil⟩ := numberFacts outOf outOfNumber
          refine ⟨score, outOf, entries, scorePoints, outOfPoints, outOfNumber, ?_⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1», scoreKey,
            outOfKey, scoreNil, outOfNil, Erlang.maps.«put/3», Erlang.erlang.«is_map/1»]
      have fold : ∀ input : Lynx.Term, «numeric_attempts?/1» input = .ok Lynx.Term.true →
          Erlang.erlang.«is_list/1» input = .ok Lynx.Term.true ∧
          ∃ output : Lynx.Term,
            (∀ depth, Elixir.Enum.«-map/2-lists^map/1-/2»
                (Lynx.Dispatcher.ofTable Erlang.program.fun_table depth) input
                (.function false "Elixir.Oli.Delivery.Attempts.Scoring"
                  "-translate_nils/1-fun-0-" 1 #[]) =
              .ok output) ∧
            Erlang.erlang.«is_list/1» output = .ok Lynx.Term.true ∧
            Erlang.erlang.«length/1» output = Erlang.erlang.«length/1» input ∧
            ∀ (depth : Nat) (total largest : Lynx.Term),
              Elixir.Enum.«-reduce/3-lists^foldl/2-/3»
                  (Lynx.Dispatcher.ofTable Erlang.program.fun_table depth) output
                  (.tuple #[total, largest])
                  (.function false "Elixir.Oli.Delivery.Attempts.Scoring"
                    "-calculate_score/2-fun-0-" 2 #[]) =
                («add_percentages_left/2» input total >>= fun sum =>
                  «largest_out_of/2» input largest >>= fun max =>
                    pure (.tuple #[sum, max])) := by
        intro input
        induction input with
        | nil =>
          intro _
          refine ⟨rfl, .nil, fun depth => by
            simp [Elixir.Enum.«-map/2-lists^map/1-/2», Erlang.erlang.«is_function/2»], rfl, rfl, ?_⟩
          intro depth total largest
          simp [Elixir.Enum.«-reduce/3-lists^foldl/2-/3», Erlang.erlang.«is_function/2»,
            «add_percentages_left/2», «largest_out_of/2»]
        | cons head tail _ ih =>
          intro valid
          rcases keys : Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] head with
            _ | ⟨outOf, _ | ⟨score, _ | ⟨extra, rest⟩⟩⟩
          all_goals simp [«numeric_attempts?/1», keys] at valid
          obtain ⟨⟨scoreOk, outOfOk⟩, tailOk⟩ := valid
          obtain ⟨_, output, mapped, outputList, outputLength, folded⟩ := ih tailOk
          obtain ⟨scorePoints, outOfPoints, entries, scorePts, outOfPts, outOfNumber, translatedOk⟩ :=
            translated head score outOf keys scoreOk outOfOk
          obtain ⟨scoreKey', outOfKey'⟩ := putKeys entries scorePoints outOfPoints
          have percentOk : «attempt_percentage/1» head = «percentage/2» scorePoints outOfPoints := by
            simp [«attempt_percentage/1», keys, scorePts, outOfPts]
          have outOfKey : Lynx.Term.getMapKeys [Lynx.Term.atom "out_of"] head = [outOf] :=
            (split head outOf score keys).2
          refine ⟨rfl, .cons (.map ((Lynx.Term.atom "out_of", outOfPoints) ::
            (Lynx.Term.atom "score", scorePoints) :: entries)) output, ?_, rfl, ?_, ?_⟩
          · intro depth
            simp [Elixir.Enum.«-map/2-lists^map/1-/2», translatedOk, mapped]
          · simp [Erlang.erlang.«length/1», outputLength]
          · intro depth total largest
            simp [Elixir.Enum.«-reduce/3-lists^foldl/2-/3»,
              Elixir.Oli.Delivery.Attempts.Scoring.«-calculate_score/2-fun-0-/2»,
              scoreKey', outOfKey', pct _ _ outOfNumber, folded,
              «add_percentages_left/2», «largest_out_of/2», percentOk, outOfKey, outOfPts]
            by_cases below :
                (Lynx.Term.compare (Lynx.Term.fuel largest outOfPoints) largest outOfPoints).isLT <;>
              simp [Erlang.erlang.«</2», below]
        | _ => intro valid; simp [«numeric_attempts?/1»] at valid
      have req := requires
      simp [«average_strategy_scales_the_mean_percentage_to_the_largest_out_of:requires/1»] at req
      obtain ⟨⟨_, numeric⟩, averageOk⟩ := req
      rcases averageIs : «average_score/1» items with exception | average
      · simp [averageIs] at averageOk
      simp only [«average_score/1»] at averageIs
      rcases sumIs : «add_percentages_left/2» items (.integer 0) with exception | sum
      · simp [sumIs] at averageIs
      rcases lengthIs : Erlang.erlang.«length/1» items with exception | count
      · simp [sumIs, lengthIs] at averageIs
      rcases meanIs : Erlang.erlang.«//2» sum count with exception | mean
      · simp [sumIs, lengthIs, meanIs] at averageIs
      rcases largestIs : «largest_out_of/2» items (.integer 0) with exception | largest
      · simp [sumIs, lengthIs, meanIs, largestIs] at averageIs
      simp [sumIs, lengthIs, meanIs, largestIs] at averageIs
      obtain ⟨itemsList, output, mapped, outputList, outputLength, folded⟩ := fold items numeric
      have strategy : Elixir.Oli.Resources.ScoringStrategy.«get_type_by_id/1» (.integer 1) =
          .ok (.bitstring ⟨#[97, 118, 101, 114, 97, 103, 101]⟩ 0 (by decide)) := by
        rfl
      refine ⟨0, fun depth _ => ?_⟩
      simp only [Lynx.apply_eq,
        «average_strategy_scales_the_mean_percentage_to_the_largest_out_of:ensures/1»]
      rw [Elixir.Oli.Delivery.Attempts.Scoring.«calculate_score/2».eq_def]
      simp [Erlang.erlang.«is_number/1», strategy,
        Elixir.Oli.Delivery.Attempts.Scoring.«translate_nils/1», Elixir.Enum.«map/2», itemsList,
        mapped]
      rw [Elixir.Oli.Delivery.Attempts.Scoring.«calculate_score/2».eq_def]
      simp [Erlang.erlang.«is_number/1», Elixir.Enum.«reduce/3», outputList, folded, outputLength,
        «average_score/1», sumIs, lengthIs, meanIs, largestIs, averageIs]
      """
    )
  end

  laws "B best" do
    # Attempts are maps, so p.score never reports a non-map.
    cutoff(&:elixir_erl_pass.no_parens_remote/2)

    # The "best" clause never reaches the "most_recent" sort by date.
    cutoff(&Enum.sort_by/3)
    cutoff(&DateTime.compare/2)

    # Only lists are enumerated, so no other Enumerable implementation is reached.
    cutoff(&Enumerable.DBConnection.PrepareStream.reduce/3)
    cutoff(&Enumerable.DBConnection.Stream.reduce/3)
    cutoff(&Enumerable.Date.Range.reduce/3)
    cutoff(&Enumerable.Ecto.Adapters.SQL.Stream.reduce/3)
    cutoff(&Enumerable.File.Stream.reduce/3)
    cutoff(&Enumerable.Floki.HTMLTree.reduce/3)
    cutoff(&Enumerable.Function.reduce/3)
    cutoff(&Enumerable.GenEvent.Stream.reduce/3)
    cutoff(&Enumerable.HashDict.reduce/3)
    cutoff(&Enumerable.HashSet.reduce/3)
    cutoff(&Enumerable.IO.Stream.reduce/3)
    cutoff(&Enumerable.Jason.OrderedObject.reduce/3)
    cutoff(&Enumerable.LazyHTML.reduce/3)
    cutoff(&Enumerable.Map.reduce/3)
    cutoff(&Enumerable.MapSet.reduce/3)
    cutoff(&Enumerable.Phoenix.LiveView.LiveStream.reduce/3)
    cutoff(&Enumerable.Postgrex.Stream.reduce/3)
    cutoff(&Enumerable.Range.reduce/3)
    cutoff(&Enumerable.Req.Response.Async.reduce/3)
    cutoff(&Enumerable.Stream.reduce/3)
    cutoff(&Enumerable.Table.Mapper.reduce/3)
    cutoff(&Enumerable.Table.Zipper.reduce/3)
    cutoff(&Enumerable.Timex.Interval.reduce/3)
    cutoff(&Enum.map_range/4)
    cutoff(&Enum.reduce_range/5)

    # calculate_score/2 calls itself: an id becomes a strategy name, and an
    # unknown strategy becomes "average". Lean cannot infer a measure for that.
    termination_suffix(&Scoring.calculate_score/2, ~LEAN"partial_fixpoint")

    law(best_strategy_returns_an_attempt_with_the_highest_percentage(items),
      requires: numeric_attempts?(items) and finite_percentages?(items),
      expects: best_result?(Scoring.calculate_score(@best, items), items),
      proof: ~LEAN"""
      have split (m o s : Lynx.Term)
          (keys : Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] m = [o, s]) :
          Lynx.Term.getMapKeys [Lynx.Term.atom "score"] m = [s] ∧
            Lynx.Term.getMapKeys [Lynx.Term.atom "out_of"] m = [o] := by
        cases m <;> simp [Lynx.Term.getMapKeys] at keys ⊢
        rename_i entries
        revert keys
        cases Option.map Prod.snd (List.find? (fun entry => decide (Lynx.Term.compareExact
            (Lynx.Term.fuel (Lynx.Term.atom "out_of") entry.1) (Lynx.Term.atom "out_of") entry.1 =
              Ordering.eq)) entries) <;>
          cases Option.map Prod.snd (List.find? (fun entry => decide (Lynx.Term.compareExact
            (Lynx.Term.fuel (Lynx.Term.atom "score") entry.1) (Lynx.Term.atom "score") entry.1 =
              Ordering.eq)) entries) <;>
          simp <;> intro outOf score <;> exact ⟨score, outOf⟩
      have pct (score outOf : Lynx.Term)
          (number : Erlang.erlang.«is_number/1» outOf = .ok Lynx.Term.true) :
          Elixir.Oli.Delivery.Attempts.Scoring.«safe_percentage/2» score outOf =
            «percentage/2» score outOf := by
        cases outOf <;> simp [Erlang.erlang.«is_number/1»] at number
        · rename_i n
          by_cases zero : n = 0 <;>
            simp [Elixir.Oli.Delivery.Attempts.Scoring.«safe_percentage/2», «percentage/2»,
              Lynx.Term.isMember, zero]
        · rename_i f
          rcases f with ⟨negative, exponent, fraction⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«safe_percentage/2», «percentage/2»,
            Lynx.Term.isMember, Erlang.erlang.«==/2», Lynx.Term.FiniteFloat.toRat_eq_zero]
          by_cases zeroExponent : exponent = 0 <;> by_cases zeroFraction : fraction = 0 <;>
            simp [zeroExponent, zeroFraction]
          all_goals (cases negative <;> simp)
      have putKeys (entries : List (Lynx.Term × Lynx.Term)) (score outOf : Lynx.Term) :
          Lynx.Term.getMapKeys [Lynx.Term.atom "score"]
              (.map ((Lynx.Term.atom "out_of", outOf) :: (Lynx.Term.atom "score", score) :: entries)) =
            [score] ∧
          Lynx.Term.getMapKeys [Lynx.Term.atom "out_of"]
              (.map ((Lynx.Term.atom "out_of", outOf) :: (Lynx.Term.atom "score", score) :: entries)) =
            [outOf] := by
        simp [Lynx.Term.getMapKeys]
      have nullable (value : Lynx.Term) (ok : «nullable_number?/1» value = .ok Lynx.Term.true) :
          value = .atom "nil" ∨ Erlang.erlang.«is_number/1» value = .ok Lynx.Term.true := by
        cases value <;> simp [«nullable_number?/1», Erlang.erlang.«is_number/1»] at ok ⊢
        split at ok <;> simp_all [Erlang.erlang.«is_number/1»]
      have numberFacts (value : Lynx.Term)
          (number : Erlang.erlang.«is_number/1» value = .ok Lynx.Term.true) :
          «points/1» value = .ok value ∧
            Erlang.erlang.«==/2» value (Lynx.Term.atom "nil") = .ok (Lynx.Term.atom "false") := by
        cases value <;> simp [Erlang.erlang.«is_number/1»] at number <;>
          simp [«points/1», Erlang.erlang.«==/2»]
      have translated (attempt score outOf : Lynx.Term)
          (keys : Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] attempt =
            [outOf, score])
          (scoreOk : «nullable_number?/1» score = .ok Lynx.Term.true)
          (outOfOk : «nullable_number?/1» outOf = .ok Lynx.Term.true) :
          ∃ scorePoints outOfPoints entries,
            «points/1» score = .ok scorePoints ∧ «points/1» outOf = .ok outOfPoints ∧
            Erlang.erlang.«is_number/1» outOfPoints = .ok Lynx.Term.true ∧
            Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1» attempt =
              .ok (.map ((Lynx.Term.atom "out_of", outOfPoints) ::
                (Lynx.Term.atom "score", scorePoints) :: entries)) := by
        obtain ⟨scoreKey, outOfKey⟩ := split attempt outOf score keys
        cases attempt
        all_goals try (simp [Lynx.Term.getMapKeys] at scoreKey; done)
        rename_i entries
        rcases nullable score scoreOk with rfl | scoreNumber <;>
          rcases nullable outOf outOfOk with rfl | outOfNumber
        · refine ⟨.integer 0, .integer 0, entries, by simp [«points/1»], by simp [«points/1»],
            by simp [Erlang.erlang.«is_number/1»], ?_⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1», scoreKey,
            outOfKey, Erlang.maps.«put/3», Erlang.erlang.«is_map/1»]
        · obtain ⟨outOfPoints, outOfNil⟩ := numberFacts outOf outOfNumber
          refine ⟨.integer 0, outOf, entries, by simp [«points/1»], outOfPoints, outOfNumber, ?_⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1», scoreKey,
            outOfKey, outOfNil, Erlang.maps.«put/3», Erlang.erlang.«is_map/1»]
        · obtain ⟨scorePoints, scoreNil⟩ := numberFacts score scoreNumber
          refine ⟨score, .integer 0, entries, scorePoints, by simp [«points/1»],
            by simp [Erlang.erlang.«is_number/1»], ?_⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1», scoreKey,
            outOfKey, scoreNil, Erlang.maps.«put/3», Erlang.erlang.«is_map/1»]
        · obtain ⟨scorePoints, scoreNil⟩ := numberFacts score scoreNumber
          obtain ⟨outOfPoints, outOfNil⟩ := numberFacts outOf outOfNumber
          refine ⟨score, outOf, entries, scorePoints, outOfPoints, outOfNumber, ?_⟩
          simp [Elixir.Oli.Delivery.Attempts.Scoring.«-translate_nils/1-fun-0-/1», scoreKey,
            outOfKey, scoreNil, outOfNil, Erlang.maps.«put/3», Erlang.erlang.«is_map/1»]
      have geTrans {a b c : Lynx.Term} (first : (Lynx.Term.compare (Lynx.Term.fuel a b) a b).isGE = true)
          (second : (Lynx.Term.compare (Lynx.Term.fuel b c) b c).isGE = true) : (Lynx.Term.compare (Lynx.Term.fuel a c) a c).isGE = true := by
        cases ab : Lynx.Term.compare (Lynx.Term.fuel a b) a b <;> simp [ab] at first <;>
          cases bc : Lynx.Term.compare (Lynx.Term.fuel b c) b c <;> simp [bc] at second
        · rw [Lynx.Term.compare_eq_trans ab bc]; rfl
        · rw [Lynx.Term.compare_gt_of_eq_of_gt ab bc]; rfl
        · rw [Lynx.Term.compare_gt_of_lt (Lynx.Term.compare_lt_of_eq_of_lt
            (Lynx.Term.compare_eq_symm bc) (Lynx.Term.compare_lt_of_gt ab))]; rfl
        · rw [Lynx.Term.compare_gt_trans ab bc]; rfl
      have ltOfNotGe {a b : Lynx.Term} (notGe : ¬ (Lynx.Term.compare (Lynx.Term.fuel a b) a b).isGE = true) : Lynx.Term.compare (Lynx.Term.fuel a b) a b = .lt := by
        cases ab : Lynx.Term.compare (Lynx.Term.fuel a b) a b <;> simp_all
      have geOfGeLt {a b c : Lynx.Term} (first : (Lynx.Term.compare (Lynx.Term.fuel a b) a b).isGE = true) (second : Lynx.Term.compare (Lynx.Term.fuel c b) c b = .lt) :
          (Lynx.Term.compare (Lynx.Term.fuel a c) a c).isGE = true :=
        geTrans first (by rw [Lynx.Term.compare_gt_of_lt second]; rfl)
      have ltNotGe {a b : Lynx.Term} (less : Lynx.Term.compare (Lynx.Term.fuel a b) a b = .lt) (atLeast : (Lynx.Term.compare (Lynx.Term.fuel a b) a b).isGE = true) : False := by
        rw [less] at atLeast; exact absurd atLeast (by decide)
      have geSelf (a : Lynx.Term) : (Lynx.Term.compare (Lynx.Term.fuel a a) a a).isGE = true := by
        rw [Lynx.Term.compare_self]; rfl
      have pointsOk (value : Lynx.Term) : ∃ points, «points/1» value = .ok points := by
        unfold «points/1»; split <;> exact ⟨_, rfl⟩
      have asList : ∀ t : Lynx.Term, «numeric_attempts?/1» t = .ok Lynx.Term.true →
          ∃ xs : List Lynx.Term, t = Lynx.Term.list xs ∧ ∀ x ∈ xs, ∃ o s,
            Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] x = [o, s] ∧
            «nullable_number?/1» s = .ok Lynx.Term.true ∧
            «nullable_number?/1» o = .ok Lynx.Term.true := by
        intro t
        induction t with
        | nil => intro _; exact ⟨[], rfl, by simp⟩
        | cons head tail _ ih =>
          intro valid
          rcases keys : Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] head with
            _ | ⟨o, _ | ⟨s, _ | ⟨extra, rest⟩⟩⟩
          all_goals simp [«numeric_attempts?/1», keys] at valid
          obtain ⟨⟨scoreOk, outOfOk⟩, tailOk⟩ := valid
          obtain ⟨xs, rfl, shape⟩ := ih tailOk
          refine ⟨head :: xs, rfl, ?_⟩
          intro x member
          simp at member
          rcases member with rfl | member
          · exact ⟨o, s, keys, scoreOk, outOfOk⟩
          · exact shape x member
        | _ => intro valid; simp [«numeric_attempts?/1»] at valid
      have finiteList : ∀ xs : List Lynx.Term,
          «finite_percentages?/1» (Lynx.Term.list xs) = .ok Lynx.Term.true →
          ∀ x ∈ xs, ∃ p, «attempt_percentage/1» x = .ok p := by
        intro xs
        induction xs with
        | nil => intro _ x member; simp at member
        | cons head rest ih =>
          intro finite x member
          simp only [Lynx.Term.list, «finite_percentages?/1»] at finite
          rcases headIs : «attempt_percentage/1» head with exception | p
          · simp [headIs] at finite
          simp [headIs] at finite
          obtain ⟨_, restOk⟩ := finite
          simp at member
          rcases member with rfl | member
          · exact ⟨p, headIs⟩
          · exact ih restOk x member
      have fold : ∀ xs : List Lynx.Term,
          (∀ x ∈ xs, ∃ o s, Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] x = [o, s] ∧
            «nullable_number?/1» s = .ok Lynx.Term.true ∧
            «nullable_number?/1» o = .ok Lynx.Term.true ∧
            ∃ p, «attempt_percentage/1» x = .ok p) →
          ∃ output : Lynx.Term,
            (∀ depth, Elixir.Enum.«-map/2-lists^map/1-/2»
                (Lynx.Dispatcher.ofTable Erlang.program.fun_table depth) (Lynx.Term.list xs)
                (.function false "Elixir.Oli.Delivery.Attempts.Scoring"
                  "-translate_nils/1-fun-0-" 1 #[]) =
              .ok output) ∧
            Erlang.erlang.«is_list/1» output = .ok Lynx.Term.true ∧
            ∀ (depth : Nat) (s o b : Lynx.Term), ∃ s' o' b',
              Elixir.Enum.«-reduce/3-lists^foldl/2-/3»
                  (Lynx.Dispatcher.ofTable Erlang.program.fun_table depth) output
                  (.tuple #[s, o, b])
                  (.function false "Elixir.Oli.Delivery.Attempts.Scoring"
                    "-calculate_score/2-fun-1-" 2 #[]) =
                .ok (.tuple #[s', o', b']) ∧
              (Lynx.Term.compare (Lynx.Term.fuel b' b) b' b).isGE = true ∧
              (∀ x ∈ xs, ∀ p, «attempt_percentage/1» x = .ok p → (Lynx.Term.compare (Lynx.Term.fuel b' p) b' p).isGE = true) ∧
              ((s' = s ∧ o' = o ∧ b' = b ∧
                  ∀ x ∈ xs, ∀ p, «attempt_percentage/1» x = .ok p → Lynx.Term.compare (Lynx.Term.fuel p b) p b = .lt) ∨
                (∃ x ∈ xs, ∃ ox sx, Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] x = [ox, sx] ∧
                  «points/1» sx = .ok s' ∧ «points/1» ox = .ok o' ∧
                  «percentage/2» s' o' = .ok b')) := by
        intro xs
        induction xs with
        | nil =>
          intro _
          refine ⟨.nil, fun depth => by
            simp [Elixir.Enum.«-map/2-lists^map/1-/2», Erlang.erlang.«is_function/2»], rfl, ?_⟩
          intro depth s o b
          refine ⟨s, o, b, by
            simp [Elixir.Enum.«-reduce/3-lists^foldl/2-/3», Erlang.erlang.«is_function/2»],
            geSelf b, by simp, Or.inl ⟨rfl, rfl, rfl, by simp⟩⟩
        | cons x xs ih =>
          intro valid
          obtain ⟨o, s, keys, scoreOk, outOfOk, p, percentIs⟩ := valid x (by simp)
          obtain ⟨output, mapped, outputList, folded⟩ :=
            ih (fun y member => valid y (by simp [member]))
          obtain ⟨scorePoints, outOfPoints, entries, scorePts, outOfPts, outOfNumber, translatedOk⟩ :=
            translated x s o keys scoreOk outOfOk
          obtain ⟨scoreKey', outOfKey'⟩ := putKeys entries scorePoints outOfPoints
          have percentEq : «attempt_percentage/1» x = «percentage/2» scorePoints outOfPoints := by
            simp [«attempt_percentage/1», keys, scorePts, outOfPts]
          have percentOk : «percentage/2» scorePoints outOfPoints = .ok p := by
            rw [← percentEq]; exact percentIs
          refine ⟨.cons (.map ((Lynx.Term.atom "out_of", outOfPoints) ::
            (Lynx.Term.atom "score", scorePoints) :: entries)) output, ?_, rfl, ?_⟩
          · intro depth
            simp [Lynx.Term.list, Elixir.Enum.«-map/2-lists^map/1-/2», translatedOk, mapped]
          intro depth s0 o0 b0
          by_cases better : (Lynx.Term.compare (Lynx.Term.fuel p b0) p b0).isGE = true
          · obtain ⟨s', o', b', result, above, every, kept⟩ := folded depth scorePoints outOfPoints p
            refine ⟨s', o', b', ?_, geTrans above better, ?_, ?_⟩
            · simp [Elixir.Enum.«-reduce/3-lists^foldl/2-/3»,
                Elixir.Oli.Delivery.Attempts.Scoring.«-calculate_score/2-fun-1-/2»,
                scoreKey', outOfKey', pct _ _ outOfNumber, percentOk, Erlang.erlang.«>=/2»,
                better, result]
            · intro y member q percentQ
              simp at member
              rcases member with rfl | member
              · rw [percentIs] at percentQ; cases percentQ; exact above
              · exact every y member q percentQ
            · rcases kept with ⟨rfl, rfl, rfl, _⟩ | ⟨y, member, oy, sy, keysY, scoreY, outOfY, percentY⟩
              · exact Or.inr ⟨x, by simp, o, s, keys, scorePts, outOfPts, percentOk⟩
              · exact Or.inr ⟨y, by simp [member], oy, sy, keysY, scoreY, outOfY, percentY⟩
          · have below := ltOfNotGe better
            obtain ⟨s', o', b', result, above, every, kept⟩ := folded depth s0 o0 b0
            refine ⟨s', o', b', ?_, above, ?_, ?_⟩
            · simp [Elixir.Enum.«-reduce/3-lists^foldl/2-/3»,
                Elixir.Oli.Delivery.Attempts.Scoring.«-calculate_score/2-fun-1-/2»,
                scoreKey', outOfKey', pct _ _ outOfNumber, percentOk, Erlang.erlang.«>=/2»,
                better, result]
            · intro y member q percentQ
              simp at member
              rcases member with rfl | member
              · rw [percentIs] at percentQ; cases percentQ; exact geOfGeLt above below
              · exact every y member q percentQ
            · rcases kept with ⟨rfl, rfl, rfl, lower⟩ | ⟨y, member, rest⟩
              · refine Or.inl ⟨rfl, rfl, rfl, ?_⟩
                intro y member q percentQ
                simp at member
                rcases member with rfl | member
                · rw [percentIs] at percentQ; cases percentQ; exact below
                · exact lower y member q percentQ
              · exact Or.inr ⟨y, by simp [member], rest⟩
      have anyTrue : ∀ xs : List Lynx.Term,
          (∀ x ∈ xs, ∃ p, «attempt_percentage/1» x = .ok p) →
          (∃ x ∈ xs, ∃ p, «attempt_percentage/1» x = .ok p ∧ (Lynx.Term.compare (Lynx.Term.fuel p (Lynx.Term.float ⟨false, 0, 0⟩)) p (Lynx.Term.float ⟨false, 0, 0⟩)).isGE = true) →
          «any_non_negative_percentage?/1» (Lynx.Term.list xs) = .ok Lynx.Term.true := by
        intro xs
        induction xs with
        | nil => intro _ witness; simp at witness
        | cons x rest ih =>
          intro total witness
          obtain ⟨y, member, q, percentQ, atLeast⟩ := witness
          simp at member
          rcases member with rfl | member
          · simp [Lynx.Term.list, «any_non_negative_percentage?/1», percentQ,
              Erlang.erlang.«>=/2», atLeast]
          · obtain ⟨p, percentP⟩ := total x (by simp)
            simp [Lynx.Term.list, «any_non_negative_percentage?/1», percentP,
              Erlang.erlang.«>=/2»,
              ih (fun z member => total z (by simp [member])) ⟨y, member, q, percentQ, atLeast⟩]
      have anyFalse : ∀ xs : List Lynx.Term,
          (∀ x ∈ xs, ∃ p, «attempt_percentage/1» x = .ok p) →
          ¬ (∃ x ∈ xs, ∃ p, «attempt_percentage/1» x = .ok p ∧ (Lynx.Term.compare (Lynx.Term.fuel p (Lynx.Term.float ⟨false, 0, 0⟩)) p (Lynx.Term.float ⟨false, 0, 0⟩)).isGE = true) →
          «any_non_negative_percentage?/1» (Lynx.Term.list xs) = .ok (Lynx.Term.atom "false") := by
        intro xs
        induction xs with
        | nil => intro _ _; simp [Lynx.Term.list, «any_non_negative_percentage?/1»]
        | cons x rest ih =>
          intro total none
          obtain ⟨p, percentP⟩ := total x (by simp)
          have notHere : ¬ (Lynx.Term.compare (Lynx.Term.fuel p (Lynx.Term.float ⟨false, 0, 0⟩)) p (Lynx.Term.float ⟨false, 0, 0⟩)).isGE = true := fun atLeast => none ⟨x, by simp, p, percentP, atLeast⟩
          have notRest : ¬ (∃ y ∈ rest, ∃ q, «attempt_percentage/1» y = .ok q ∧ (Lynx.Term.compare (Lynx.Term.fuel q (Lynx.Term.float ⟨false, 0, 0⟩)) q (Lynx.Term.float ⟨false, 0, 0⟩)).isGE = true) :=
            fun ⟨y, member, q, percentQ, atLeast⟩ => none ⟨y, by simp [member], q, percentQ, atLeast⟩
          simp [Lynx.Term.list, «any_non_negative_percentage?/1», percentP, Erlang.erlang.«>=/2»,
            notHere, ih (fun z member => total z (by simp [member])) notRest]
      have contains : ∀ (xs : List Lynx.Term) (score outOf : Lynx.Term),
          (∀ x ∈ xs, ∃ o s, Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] x = [o, s]) →
          (∃ x ∈ xs, ∃ ox sx, Lynx.Term.getMapKeys [Lynx.Term.atom "out_of", Lynx.Term.atom "score"] x = [ox, sx] ∧
            «points/1» sx = .ok score ∧ «points/1» ox = .ok outOf) →
          «contains_attempt?/3» (Lynx.Term.list xs) score outOf = .ok Lynx.Term.true := by
        intro xs score outOf
        induction xs with
        | nil => intro _ witness; simp at witness
        | cons x rest ih =>
          intro shape witness
          obtain ⟨o, s, keys⟩ := shape x (by simp)
          obtain ⟨ps, scorePts⟩ := pointsOk s
          obtain ⟨po, outOfPts⟩ := pointsOk o
          obtain ⟨y, member, oy, sy, keysY, scoreY, outOfY⟩ := witness
          simp at member
          rcases member with rfl | member
          · rw [keys] at keysY
            simp at keysY
            obtain ⟨rfl, rfl⟩ := keysY
            rw [scorePts] at scoreY
            rw [outOfPts] at outOfY
            cases scoreY
            cases outOfY
            simp [Lynx.Term.list, «contains_attempt?/3», keys, scorePts, outOfPts]
          · simp [Lynx.Term.list, «contains_attempt?/3», keys, scorePts, outOfPts,
              Erlang.erlang.«==/2»,
              ih (fun z member => shape z (by simp [member])) ⟨y, member, oy, sy, keysY, scoreY, outOfY⟩]
      have atLeastAll : ∀ (xs : List Lynx.Term) (q : Lynx.Term),
          (∀ x ∈ xs, ∃ p, «attempt_percentage/1» x = .ok p) →
          (∀ x ∈ xs, ∀ p, «attempt_percentage/1» x = .ok p → (Lynx.Term.compare (Lynx.Term.fuel q p) q p).isGE = true) →
          «at_least_every_percentage?/2» (Lynx.Term.list xs) q = .ok Lynx.Term.true := by
        intro xs q
        induction xs with
        | nil => intro _ _; simp [Lynx.Term.list, «at_least_every_percentage?/2»]
        | cons x rest ih =>
          intro total every
          obtain ⟨p, percentP⟩ := total x (by simp)
          simp [Lynx.Term.list, «at_least_every_percentage?/2», percentP, Erlang.erlang.«>=/2»,
            every x (by simp) p percentP,
            ih (fun z member => total z (by simp [member]))
              (fun z member => every z (by simp [member]))]
      have req := requires
      simp [«best_strategy_returns_an_attempt_with_the_highest_percentage:requires/1»] at req
      obtain ⟨numeric, finite⟩ := req
      obtain ⟨xs, rfl, shape⟩ := asList items numeric
      have total := finiteList xs finite
      obtain ⟨output, mapped, outputList, folded⟩ := fold xs (fun x member => by
        obtain ⟨o, s, keys, scoreOk, outOfOk⟩ := shape x member
        exact ⟨o, s, keys, scoreOk, outOfOk, total x member⟩)
      have strategy : Elixir.Oli.Resources.ScoringStrategy.«get_type_by_id/1» (.integer 2) =
          .ok (.bitstring ⟨#[98, 101, 115, 116]⟩ 0 (by decide)) := by
        rfl
      have itemsList : Erlang.erlang.«is_list/1» (Lynx.Term.list xs) = .ok Lynx.Term.true := by
        cases xs <;> rfl
      refine ⟨0, fun depth _ => ?_⟩
      obtain ⟨s', o', b', result, above, every, kept⟩ :=
        folded depth (.integer 0) (.integer 0) (Lynx.Term.float ⟨false, 0, 0⟩)
      simp only [Lynx.apply_eq,
        «best_strategy_returns_an_attempt_with_the_highest_percentage:ensures/1»]
      rw [Elixir.Oli.Delivery.Attempts.Scoring.«calculate_score/2».eq_def]
      simp [Erlang.erlang.«is_number/1», strategy,
        Elixir.Oli.Delivery.Attempts.Scoring.«translate_nils/1», Elixir.Enum.«map/2», itemsList,
        mapped]
      rw [Elixir.Oli.Delivery.Attempts.Scoring.«calculate_score/2».eq_def]
      simp [Erlang.erlang.«is_number/1», Elixir.Enum.«reduce/3», outputList, result,
        «best_result?/2»]
      by_cases some : ∃ x ∈ xs, ∃ p, «attempt_percentage/1» x = .ok p ∧ (Lynx.Term.compare (Lynx.Term.fuel p (Lynx.Term.float ⟨false, 0, 0⟩)) p (Lynx.Term.float ⟨false, 0, 0⟩)).isGE = true
      · rcases kept with ⟨rfl, rfl, rfl, lower⟩ | ⟨x, member, ox, sx, keysX, scoreX, outOfX, percentX⟩
        · obtain ⟨x, member, p, percentP, atLeast⟩ := some
          exact (ltNotGe (lower x member p percentP) atLeast).elim
        · simp [anyTrue xs total some, «maximal_attempt?/2», Lynx.Term.getMapKeys, percentX,
            contains xs s' o' (fun y member => by
              obtain ⟨o, s, keys, _⟩ := shape y member
              exact ⟨o, s, keys⟩) ⟨x, member, ox, sx, keysX, scoreX, outOfX⟩,
            atLeastAll xs b' total every]
      · rcases kept with ⟨rfl, rfl, rfl, _⟩ | ⟨x, member, ox, sx, keysX, scoreX, outOfX, percentX⟩
        · simp [anyFalse xs total some]
        · exfalso
          apply some
          refine ⟨x, member, b', ?_, above⟩
          simp [«attempt_percentage/1», keysX, scoreX, outOfX, percentX]
      """
    )
  end

  laws "MR most recent" do
    # The sorter is a function, so List.keysort/3 never takes the :asc path.
    cutoff(&:lists.keysort/2)
    # Lean cannot infer measures for OTP's merge sort or Integer.gcd.
    termination_suffix(&:lists.fmergel/4, ~LEAN"partial_fixpoint", recur: true)
    termination_suffix(&Integer.gcd_positive/2, ~LEAN"partial_fixpoint")
    # DateTime.compare/2 calls calendar.naive_datetime_to_iso_days/7 through apply/3.
    dynamic(&Calendar.ISO.naive_datetime_to_iso_days/7)
    # Premise dates are valid, so Calendar.ISO never raises "invalid date": the message is
    # never built and the exception never created.
    cutoff(&Calendar.ISO.date_to_string/3)
    cutoff(&String.Chars.to_string/1)
    cutoff(&ArgumentError.exception/1)

    # Attempts are maps, so p.score never reports a non-map.
    cutoff(&:elixir_erl_pass.no_parens_remote/2)

    # Only lists are enumerated, so no other Enumerable implementation is reached.
    cutoff(&Enumerable.DBConnection.PrepareStream.reduce/3)
    cutoff(&Enumerable.DBConnection.Stream.reduce/3)
    cutoff(&Enumerable.Date.Range.reduce/3)
    cutoff(&Enumerable.Ecto.Adapters.SQL.Stream.reduce/3)
    cutoff(&Enumerable.File.Stream.reduce/3)
    cutoff(&Enumerable.Floki.HTMLTree.reduce/3)
    cutoff(&Enumerable.Function.reduce/3)
    cutoff(&Enumerable.GenEvent.Stream.reduce/3)
    cutoff(&Enumerable.HashDict.reduce/3)
    cutoff(&Enumerable.HashSet.reduce/3)
    cutoff(&Enumerable.IO.Stream.reduce/3)
    cutoff(&Enumerable.Jason.OrderedObject.reduce/3)
    cutoff(&Enumerable.LazyHTML.reduce/3)
    cutoff(&Enumerable.Map.reduce/3)
    cutoff(&Enumerable.MapSet.reduce/3)
    cutoff(&Enumerable.Phoenix.LiveView.LiveStream.reduce/3)
    cutoff(&Enumerable.Postgrex.Stream.reduce/3)
    cutoff(&Enumerable.Range.reduce/3)
    cutoff(&Enumerable.Req.Response.Async.reduce/3)
    cutoff(&Enumerable.Stream.reduce/3)
    cutoff(&Enumerable.Table.Mapper.reduce/3)
    cutoff(&Enumerable.Table.Zipper.reduce/3)
    cutoff(&Enumerable.Timex.Interval.reduce/3)
    cutoff(&Enum.map_range/4)
    cutoff(&Enum.reduce_range/5)

    # calculate_score/2 calls itself: an id becomes a strategy name, and an
    # unknown strategy becomes "average". Lean cannot infer a measure for that.
    termination_suffix(&Scoring.calculate_score/2, ~LEAN"partial_fixpoint")

    law(most_recent_strategy_returns_the_latest_evaluated_attempt(items),
      requires: dated_attempts?(items) and any_evaluated?(items),
      expects: latest_attempt?(Scoring.calculate_score(@most_recent, items), items)
    )
  end

  describe "the laws hold on concrete attempts" do
    test "the integer control adds every score and every out_of" do
      assert integer_total_adds_scores_and_out_ofs([
               %{score: 3, out_of: 5},
               %{score: 7, out_of: 10}
             ])

      assert integer_total_adds_scores_and_out_ofs([])
    end

    test "total admits an aggregate produced by an earlier total" do
      first = [%{score: 600_000.0, out_of: 600_000.0}, %{score: 600_000.0, out_of: 600_000.0}]
      assert total_strategy_adds_points_left_to_right(first)

      %Result{score: score, out_of: out_of} = Scoring.calculate_score(@total, first)
      assert total_strategy_adds_points_left_to_right([%{score: score, out_of: out_of}])
    end

    test "total adds float points and counts a missing score or out_of as zero" do
      assert total_strategy_adds_points_left_to_right([
               %{score: 1.5, out_of: nil},
               %{score: nil, out_of: 2.0},
               %{score: 0.5, out_of: 1.0}
             ])
    end

    test "average averages percentages and scales them to the largest out_of" do
      assert average_strategy_scales_the_mean_percentage_to_the_largest_out_of([
               %{score: 1.0, out_of: 2.0},
               %{score: 9.0, out_of: 10.0}
             ])
    end

    test "best returns the highest percentage even when it is not the last attempt" do
      assert best_strategy_returns_an_attempt_with_the_highest_percentage([
               %{score: 9.0, out_of: 10.0},
               %{score: 10.0, out_of: 20.0},
               %{score: nil, out_of: nil}
             ])
    end

    test "most recent returns the attempt evaluated last whatever the list order" do
      assert most_recent_strategy_returns_the_latest_evaluated_attempt([
               %{score: 9.0, out_of: 10.0, date_evaluated: ~U[2026-03-02 10:00:00Z]},
               %{score: 1.0, out_of: 10.0, date_evaluated: ~U[2026-03-01 10:00:00Z]},
               %{score: 5.0, out_of: 10.0, date_evaluated: nil}
             ])
    end
  end

  describe "best when no percentage is zero or more" do
    test "best returns zero out of zero when every percentage is negative" do
      assert best_strategy_returns_an_attempt_with_the_highest_percentage([
               %{score: -1.0, out_of: 2.0},
               %{score: -3.0, out_of: 4.0}
             ])
    end
  end

  describe "the laws refuse inputs outside their domain" do
    test "average refuses an empty list of attempts" do
      assert_raise ArgumentError, fn ->
        average_strategy_scales_the_mean_percentage_to_the_largest_out_of([])
      end
    end

    test "total excludes attempts whose sum overflows a float" do
      assert_raise ArithmeticError, fn ->
        total_strategy_adds_points_left_to_right([
          %{score: 1.0e308, out_of: 1.0e308},
          %{score: 1.0e308, out_of: 1.0e308}
        ])
      end
    end

    test "most recent refuses attempts that were never evaluated" do
      assert_raise ArgumentError, fn ->
        most_recent_strategy_returns_the_latest_evaluated_attempt([
          %{score: 1.0, out_of: 1.0, date_evaluated: nil}
        ])
      end
    end
  end

  defp integer_attempts?([]), do: true

  defp integer_attempts?([%{score: score, out_of: out_of} | rest])
       when is_integer(score) and is_integer(out_of),
       do: integer_attempts?(rest)

  defp integer_attempts?(_), do: false

  defp sum_scores([]), do: 0
  defp sum_scores([%{score: score} | rest]), do: score + sum_scores(rest)

  defp sum_out_ofs([]), do: 0
  defp sum_out_ofs([%{out_of: out_of} | rest]), do: out_of + sum_out_ofs(rest)

  defp numeric_attempts?([]), do: true

  defp numeric_attempts?([%{score: score, out_of: out_of} | rest]),
    do: nullable_number?(score) and nullable_number?(out_of) and numeric_attempts?(rest)

  defp numeric_attempts?(_items), do: false

  defp finite_totals?(items),
    do: is_number(add_left(items, :score, 0)) and is_number(add_left(items, :out_of, 0))

  defp finite_percentages?([]), do: true

  defp finite_percentages?([attempt | rest]),
    do: is_float(attempt_percentage(attempt)) and finite_percentages?(rest)

  defp average_score(items),
    do: add_percentages_left(items, 0) / length(items) * largest_out_of(items, 0)

  defp points(nil), do: 0
  defp points(value), do: value

  defp add_left([], _field, sum), do: sum

  defp add_left([attempt | rest], field, sum),
    do: add_left(rest, field, sum + points(Map.fetch!(attempt, field)))

  defp percentage(_score, out_of) when out_of == 0, do: 0.0
  defp percentage(score, out_of), do: score / out_of

  defp attempt_percentage(%{score: score, out_of: out_of}),
    do: percentage(points(score), points(out_of))

  defp add_percentages_left([], sum), do: sum

  defp add_percentages_left([attempt | rest], sum),
    do: add_percentages_left(rest, sum + attempt_percentage(attempt))

  defp largest_out_of([], largest), do: largest

  defp largest_out_of([%{out_of: out_of} | rest], largest) do
    out_of = points(out_of)

    case largest < out_of do
      true -> largest_out_of(rest, out_of)
      false -> largest_out_of(rest, largest)
    end
  end

  defp best_result?(result, items) do
    case any_non_negative_percentage?(items) do
      true -> maximal_attempt?(result, items)
      false -> result == %Result{score: 0, out_of: 0}
    end
  end

  defp any_non_negative_percentage?([]), do: false

  defp any_non_negative_percentage?([attempt | rest]),
    do: attempt_percentage(attempt) >= 0.0 or any_non_negative_percentage?(rest)

  defp maximal_attempt?(%Result{score: score, out_of: out_of}, items),
    do:
      contains_attempt?(items, score, out_of) and
        at_least_every_percentage?(items, percentage(score, out_of))

  defp maximal_attempt?(_result, _items), do: false

  defp contains_attempt?([], _score, _out_of), do: false

  defp contains_attempt?(
         [%{score: candidate_score, out_of: candidate_out_of} | rest],
         score,
         out_of
       ),
       do:
         (points(candidate_score) == score and points(candidate_out_of) == out_of) or
           contains_attempt?(rest, score, out_of)

  defp at_least_every_percentage?([], _percentage), do: true

  defp at_least_every_percentage?([attempt | rest], percentage),
    do: percentage >= attempt_percentage(attempt) and at_least_every_percentage?(rest, percentage)

  defp dated_attempts?([]), do: true

  defp dated_attempts?([%{score: score, out_of: out_of, date_evaluated: date} | rest]),
    do:
      nullable_number?(score) and nullable_number?(out_of) and evaluation_date?(date) and
        dated_attempts?(rest)

  defp dated_attempts?(_items), do: false

  defp nullable_number?(nil), do: true
  defp nullable_number?(value), do: is_number(value)

  defp evaluation_date?(nil), do: true

  defp evaluation_date?(
         %DateTime{
           calendar: Calendar.ISO,
           time_zone: "Etc/UTC",
           zone_abbr: "UTC",
           utc_offset: 0,
           std_offset: 0
         } = date
       ),
       do:
         valid_day?(date.year, date.month, date.day) and
           Calendar.ISO.valid_time?(date.hour, date.minute, date.second, date.microsecond)

  defp evaluation_date?(_date), do: false

  # Calendar.ISO.valid_date?/3 without its Enum.member?/2 on a Range: Enum's apply/3 calls
  # would reach DateTime.compare/2's dynamic target and call back into Calendar.ISO.
  defp valid_day?(year, month, day),
    do:
      is_integer(year) and is_integer(month) and is_integer(day) and month >= 1 and month <= 12 and
        day >= 1 and day <= Calendar.ISO.days_in_month(year, month)

  defp any_evaluated?([]), do: false
  defp any_evaluated?([%{date_evaluated: nil} | rest]), do: any_evaluated?(rest)
  defp any_evaluated?([_evaluated | _rest]), do: true

  defp latest_attempt?(%Result{score: score, out_of: out_of}, items),
    do: has_latest_attempt?(items, items, score, out_of)

  defp latest_attempt?(_result, _items), do: false

  defp has_latest_attempt?([], _all, _score, _out_of), do: false

  defp has_latest_attempt?([%{date_evaluated: nil} | rest], all, score, out_of),
    do: has_latest_attempt?(rest, all, score, out_of)

  defp has_latest_attempt?(
         [%{score: candidate_score, out_of: candidate_out_of, date_evaluated: date} | rest],
         all,
         score,
         out_of
       ),
       do:
         (points(candidate_score) == score and points(candidate_out_of) == out_of and
            none_later?(all, date)) or has_latest_attempt?(rest, all, score, out_of)

  defp none_later?([], _date), do: true
  defp none_later?([%{date_evaluated: nil} | rest], date), do: none_later?(rest, date)

  defp none_later?([%{date_evaluated: other} | rest], date),
    do: DateTime.compare(other, date) != :gt and none_later?(rest, date)
end
