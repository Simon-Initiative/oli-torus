defmodule OliWeb.Components.PaymentCodes.SearchTokenTest do
  use ExUnit.Case, async: true

  alias OliWeb.Components.PaymentCodes.SearchToken

  @owner {41, 7}
  @hour 60 * 60

  test "reads back the search it stands for, without showing it" do
    token = SearchToken.encode("QP92-QTAA", @owner)

    assert SearchToken.decode(token, @owner) == {:ok, "QP92-QTAA"}
    refute token =~ ~r/qp92|qtaa/i
    refute SearchToken.encode("QP92-QTAA", @owner) == token
  end

  test "reads as an error for another admin or template" do
    token = SearchToken.encode("QP92-QTAA", @owner)

    assert SearchToken.decode(token, {42, 7}) == :error
    assert SearchToken.decode(token, {41, 8}) == :error
  end

  test "lasts twelve hours" do
    now = System.system_time(:second)
    fresh = SearchToken.encode("QP92", @owner, signed_at: now - 11 * @hour)
    expired = SearchToken.encode("QP92", @owner, signed_at: now - 13 * @hour)

    assert SearchToken.decode(fresh, @owner) == {:ok, "QP92"}
    assert SearchToken.decode(expired, @owner) == :error
  end

  test "reads anything else as an error" do
    token = SearchToken.encode("QP92", @owner)

    for other <- [nil, "", "QP92", String.slice(token, 0..-5//1), 42, %{"token" => token}] do
      assert SearchToken.decode(other, @owner) == :error
    end
  end
end
