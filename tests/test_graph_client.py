from __future__ import annotations

import base64
from email.message import EmailMessage

from smtp_oauth_proxy.graph_client import build_graph_message


def test_simple_text_message():
    raw = (
        b"Subject: Test\r\n"
        b"From: smtp@example.com\r\n"
        b"To: recipient@example.com\r\n"
        b"\r\n"
        b"Hello world\r\n"
    )
    message = build_graph_message(raw)

    assert message["subject"] == "Test"
    assert message["body"]["contentType"] == "Text"
    assert message["body"]["content"].strip() == "Hello world"
    assert message["toRecipients"] == [{"emailAddress": {"address": "recipient@example.com"}}]
    assert "attachments" not in message


def test_multiple_recipients_and_cc():
    raw = (
        b"Subject: Multi\r\n"
        b"To: a@example.com, b@example.com\r\n"
        b"Cc: c@example.com\r\n"
        b"\r\n"
        b"Body\r\n"
    )
    message = build_graph_message(raw)

    assert message["toRecipients"] == [
        {"emailAddress": {"address": "a@example.com"}},
        {"emailAddress": {"address": "b@example.com"}},
    ]
    assert message["ccRecipients"] == [{"emailAddress": {"address": "c@example.com"}}]
    assert message["bccRecipients"] == []


def test_html_body_preferred_over_plain():
    email = EmailMessage()
    email["Subject"] = "HTML"
    email["To"] = "dest@example.com"
    email.set_content("plain fallback")
    email.add_alternative("<p>rich</p>", subtype="html")

    message = build_graph_message(email.as_bytes())

    assert message["body"]["contentType"] == "HTML"
    assert "rich" in message["body"]["content"]


def test_attachment_is_base64_encoded():
    email = EmailMessage()
    email["Subject"] = "With attachment"
    email["To"] = "dest@example.com"
    email.set_content("body")
    email.add_attachment(b"file contents here", maintype="text", subtype="plain", filename="note.txt")

    message = build_graph_message(email.as_bytes())

    assert len(message["attachments"]) == 1
    attachment = message["attachments"][0]
    assert attachment["@odata.type"] == "#microsoft.graph.fileAttachment"
    assert attachment["name"] == "note.txt"
    assert base64.b64decode(attachment["contentBytes"]) == b"file contents here"


def test_from_header_is_ignored():
    # Sender identity is always GRAPH_SENDER_UPN via the /sendMail URL and
    # the Exchange Application Access Policy -- the MIME From is irrelevant
    # and must not leak into the Graph message body.
    raw = (
        b"Subject: Test\r\n"
        b"From: someone-else@example.com\r\n"
        b"To: dest@example.com\r\n"
        b"\r\n"
        b"Body\r\n"
    )
    message = build_graph_message(raw)
    assert "from" not in message
    assert "sender" not in message
