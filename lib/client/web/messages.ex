defmodule Bonfire.Fasp.Client.Web.Messages do
  @moduledoc "Plain-language text for the errors of `Bonfire.Fasp.Client` and the `fasp_ex` library."
  use Bonfire.Common.Localise
  import Untangle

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

  # a host entered with no scheme is tried over https; a provider that serves plain http answers the TLS hello with something that is no TLS record
  def error({:tls_alert, _}),
    do:
      l(
        "That host does not answer over https. A FASP on a local address needs http:// in front of the host."
      )

  # the signed answer is missing because the FASP refused our signed request: it has no record of this instance, e.g. it lost the registration
  def error({:unsigned_response, 401}),
    do: l("That FASP does not recognise this instance. Remove it and register again.")

  def error(:econnrefused), do: l("Nothing answers at that address.")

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

  # the text is kept as it was; the reason is logged, as nothing else reports it
  def error(other) do
    warn(other, "unhandled FASP error shown to the admin")
    l("Something went wrong: %{reason}", reason: inspect(other))
  end
end
