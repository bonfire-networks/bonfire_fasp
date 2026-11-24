defmodule Bonfire.Fasp.Client.Web.Messages do
  @moduledoc "Plain-language text for the errors of `Bonfire.Fasp.Client` and the `fasp_ex` library."
  use Bonfire.Common.Localise

  def error(:closed), do: l("That FASP is not accepting registrations.")
  def error(:unavailable), do: l("That FASP is not available right now. Try again later.")
  def error(:not_found), do: l("No registration is waiting for that id.")
  def error(:unauthorized), do: l("Only instance admins can manage FASPs.")
  def error(:missing_base_url), do: l("That host does not offer a FASP.")
  def error(:invalid_host_meta), do: l("That host does not offer a FASP.")
  def error(:unknown_capability), do: l("That FASP does not offer this capability.")
  def error(:capability_not_active), do: l("Turn this capability on at that FASP first.")
  def error(:invalid_response), do: l("That FASP sent an answer we could not use.")
  def error({:ssrf, _}), do: l("That address is not allowed.")

  def error({:invalid, [_ | _] = errors}),
    do:
      l("The FASP found a problem with the registration: %{details}",
        details: errors |> Enum.map(&(&1["detail"] || &1["pointer"])) |> Enum.join(", ")
      )

  def error({:invalid, _}), do: l("The FASP found a problem with the registration.")

  def error({:http_status, status}),
    do: l("The FASP answered with status %{status}.", status: status)

  def error({:unexpected_status, status}),
    do: l("The FASP answered with status %{status}.", status: status)

  def error(other), do: l("Something went wrong: %{reason}", reason: inspect(other))
end
