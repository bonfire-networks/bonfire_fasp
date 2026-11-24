defmodule Bonfire.Fasp.Admin do
  @moduledoc "The permission check shared by the admin functions of `Bonfire.Fasp.Client` and `Bonfire.Fasp.Provider.Registrations`."

  alias Bonfire.Common.Utils

  @doc "`:ok` when `opts` has `skip_boundary_check: true`, or a `current_user:` who may configure the instance, otherwise `{:error, :unauthorized}`."
  def check(opts) do
    if opts[:skip_boundary_check] == true or
         Utils.maybe_apply(
           Bonfire.Boundaries,
           :can?,
           [opts[:current_user], :configure, :instance],
           fallback_return: false
         ) == true,
       do: :ok,
       else: {:error, :unauthorized}
  end
end
