defmodule Kotatsu.Mailer do
  @moduledoc "Password-reset delivery: console (logs the link, dev default) or SMTP via gen_smtp."

  alias Kotatsu.Config

  defp valid_mailbox?(s) when is_binary(s) do
    not String.contains?(s, ["\r", "\n", "<", ">", " "]) and
      Regex.match?(~r/^[^@\s]+@[^@\s]+$/, s)
  end

  defp valid_mailbox?(_), do: false

  def send_reset(%Config{} = cfg, email, link) do
    cond do
      not valid_mailbox?(email) ->
        {:error, :invalid_recipient}

      not valid_mailbox?(cfg.smtp_from) and cfg.mail_provider == "smtp" ->
        {:error, :invalid_sender}

      cfg.mail_provider == "console" ->
        text = "Password reset\n\nYou can reset your password at #{link}\n"
        IO.puts("=== ConsoleMail ===\nTo: #{email}\nSubject: Password reset\nBody (plain):\n#{text}==================")
        :ok

      true ->
        send_smtp(cfg, email, link)
    end
  end

  defp send_smtp(cfg, email, link) do
    from = cfg.smtp_from
    raw = """
    From: #{from}\r
    To: #{email}\r
    Subject: Password reset\r
    Content-Type: text/plain; charset=utf-8\r
    \r
    You can reset your password at #{link}\r
    """

    base = [{:relay, cfg.smtp_host}, {:port, cfg.smtp_port}]

    opts =
      if cfg.smtp_username != "" do
        base ++ [{:auth, :plain}, {:username, cfg.smtp_username},
                 {:password, cfg.smtp_password}, {:tls, :always}]
      else
        base
      end

    # send/2 is a linked async spawn returning {:ok, pid} before delivery;
    # send_blocking/2 returns the receipt binary or an error tuple.
    case :gen_smtp_client.send_blocking({String.to_charlist(from), [String.to_charlist(email)], raw}, opts) do
      receipt when is_binary(receipt) -> :ok
      {:ok, _receipt} -> :ok
      {:error, _type, reason} -> {:error, reason}
      {:error, reason} -> {:error, reason}
      other -> {:error, other}
    end
  rescue
    e -> {:error, e}
  end
end
