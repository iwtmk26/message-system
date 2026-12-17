package com.message;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.atomic.AtomicReference;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.sun.net.httpserver.HttpServer;

class TeamsNotifierTest {

    private static final ObjectMapper MAPPER = new ObjectMapper();

    private static MessageRequest request(String body) {
        MessageRequest r = new MessageRequest();
        r.setDestination("山田 太郎");
        r.setReceiverName("佐藤 花子");
        r.setMessageBody(body);
        return r;
    }

    private static JsonNode card(String json) throws Exception {
        JsonNode root = MAPPER.readTree(json);
        assertEquals("message", root.get("type").asText());
        JsonNode att = root.get("attachments").get(0);
        assertEquals("application/vnd.microsoft.card.adaptive", att.get("contentType").asText());
        return att.get("content");
    }

    /* UPN があるとき: 本文の <at>名前</at> と entities の text が一字一句同じ、id は UPN */
    @Test
    void mentionWhenUpnPresent() throws Exception {
        JsonNode card = card(TeamsNotifier.buildPayload(
                request("【電話先】A社\n折り返しお願いします"), "taro.yamada@example.onmicrosoft.com"));

        JsonNode entity = card.get("msteams").get("entities").get(0);
        assertEquals("mention", entity.get("type").asText());
        assertEquals("<at>山田 太郎</at>", entity.get("text").asText());
        assertEquals("taro.yamada@example.onmicrosoft.com", entity.get("mentioned").get("id").asText());
        assertEquals("山田 太郎", entity.get("mentioned").get("name").asText());

        assertTrue(card.toString().contains("\"<at>山田 太郎</at> さんへ伝言があります。\""));
        assertEquals("AdaptiveCard", card.get("type").asText());
    }

    /* UPN がない・形が違うとき: メンションなし（名前だけ）。形が違う値を送ると投稿が失敗するため */
    @ParameterizedTest
    @ValueSource(strings = {"", "   ", "taro.yamada", "山田 太郎", "a@b", "<at>x</at>@a.com"})
    void noMentionWhenUpnMissingOrInvalid(String upn) throws Exception {
        JsonNode card = card(TeamsNotifier.buildPayload(request("本文"), upn));
        assertFalse(card.has("msteams"));
        assertFalse(card.toString().contains("<at>"));
    }

    @Test
    void noMentionWhenUpnNull() throws Exception {
        JsonNode card = card(TeamsNotifier.buildPayload(request("本文"), null));
        assertFalse(card.has("msteams"));
    }

    /* 「自分の名前」が空のときは「（未入力）」 */
    @Test
    void emptyReceiverShowsPlaceholder() throws Exception {
        MessageRequest r = request("本文");
        r.setReceiverName("");
        JsonNode card = card(TeamsNotifier.buildPayload(r, null));
        assertTrue(card.toString().contains("（未入力）"));
    }

    /* 本文に <at> を書かれても、メンションの記法として扱わない */
    @Test
    void sanitizesAtTagsInUserText() throws Exception {
        JsonNode card = card(TeamsNotifier.buildPayload(request("<at>全員</at> 見てください"), null));
        assertFalse(card.toString().contains("<at>"));
        assertTrue(card.toString().contains("全員 見てください"));
    }

    /* 改行・引用符などが JSON として正しく入る */
    @Test
    void escapesSpecialCharacters() throws Exception {
        JsonNode card = card(TeamsNotifier.buildPayload(request("1行目\n\"2行目\" \\ 3"), null));
        JsonNode last = card.get("body").get(card.get("body").size() - 1);
        assertEquals("1行目\n\"2行目\" \\ 3", last.get("text").asText());
    }

    /* 手元に立てた仮のサーバーへ送る: 202 なら成功、500 なら失敗（例外にしない）、つながらなくても例外にしない */
    @Test
    void sendReturnsTrueOn202AndFalseOnError() throws Exception {
        AtomicReference<String> received = new AtomicReference<>();
        AtomicReference<Integer> status = new AtomicReference<>(202);

        HttpServer server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/hook", ex -> {
            received.set(new String(ex.getRequestBody().readAllBytes(), StandardCharsets.UTF_8));
            ex.sendResponseHeaders(status.get(), -1);
            try (OutputStream os = ex.getResponseBody()) { /* 本文なし */ }
        });
        server.start();

        try {
            String url = "http://127.0.0.1:" + server.getAddress().getPort() + "/hook";
            TeamsNotifier notifier = new TeamsNotifier();

            assertTrue(notifier.send(url, request("本文"), "taro.yamada@example.onmicrosoft.com"));
            assertTrue(received.get().contains("taro.yamada@example.onmicrosoft.com"));
            assertTrue(received.get().contains("山田 太郎"));

            status.set(500);
            assertFalse(notifier.send(url, request("本文"), null));
        } finally {
            server.stop(0);
        }

        assertFalse(new TeamsNotifier().send("http://127.0.0.1:1/hook", request("本文"), null));
    }
}
