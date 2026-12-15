package com.message;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;

import com.fasterxml.jackson.databind.ObjectMapper;

import software.amazon.awssdk.regions.Region;
import software.amazon.awssdk.services.secretsmanager.SecretsManagerClient;
import software.amazon.awssdk.services.secretsmanager.model.GetSecretValueRequest;

/*
 * ==========================================
 * Teams Workflows の Webhook へ、Adaptive Card を送る
 *
 * - Webhook の URL は Secrets Manager から読む（コード・ログ・環境変数に URL を置かない）
 * - 宛先の社員に UPN があれば、メンションを付ける
 * - 202 は「受け付けた」だけで、投稿の成功ではない（Teams 側で失敗しても、ここでは分からない）
 * ==========================================
 */
public class TeamsNotifier {

    /* UPN の形（xxx@yyy.zz）。形が違う値を送ると、投稿自体が失敗するため、送る前に確かめる */
    private static final Pattern UPN_PATTERN =
            Pattern.compile("^[^@\\s<>\"]+@[^@\\s<>\"]+\\.[^@\\s<>\"]+$");

    private static final ObjectMapper MAPPER = new ObjectMapper();

    /* Lambda の実行環境が使い回される間は、URL を覚えておく（毎回 Secrets Manager を呼ばない） */
    private static volatile String cachedWebhookUrl;

    private final HttpClient httpClient;

    public TeamsNotifier() {
        this(HttpClient.newBuilder()
                .connectTimeout(Duration.ofSeconds(5))
                .build());
    }

    TeamsNotifier(HttpClient httpClient) {
        this.httpClient = httpClient;
    }

    /*
     * 送信する。成功（2xx）なら true。失敗は例外にせず false を返す
     * （通知の失敗で、伝言の登録を止めないため）
     */
    public boolean send(
            String webhookUrl,
            MessageRequest request,
            String destinationUpn) {

        try {

            String json = buildPayload(request, destinationUpn);

            HttpRequest httpRequest =
                    HttpRequest.newBuilder()
                            .uri(URI.create(webhookUrl))
                            .timeout(Duration.ofSeconds(10))
                            .header("Content-Type", "application/json; charset=utf-8")
                            .POST(HttpRequest.BodyPublishers.ofString(
                                    json, StandardCharsets.UTF_8))
                            .build();

            HttpResponse<String> response =
                    httpClient.send(
                            httpRequest,
                            HttpResponse.BodyHandlers.ofString());

            int status = response.statusCode();

            /* URL はログに出さない。状態コードとメンションの有無だけ */
            System.out.println(
                    "teamsWebhook status=" + status
                    + " mention=" + (isValidUpn(destinationUpn)));

            return status >= 200 && status < 300;

        } catch (Exception e) {

            /* 例外のメッセージに URL が入ることがあるため、種類だけ出す */
            System.out.println(
                    "teamsWebhook failed: " + e.getClass().getName());

            return false;

        }

    }

    /*
     * Webhook の URL を Secrets Manager から読む。
     * シークレットの値は URL の文字列そのもの（JSON にしない）。
     */
    public static String loadWebhookUrl(String secretId) {

        String url = cachedWebhookUrl;

        if (url != null) {
            return url;
        }

        try (SecretsManagerClient client =
                     SecretsManagerClient.builder()
                             .region(Region.AP_NORTHEAST_1)
                             .build()) {

            url = client.getSecretValue(
                    GetSecretValueRequest.builder()
                            .secretId(secretId)
                            .build()
            ).secretString();

        }

        if (url == null || url.isBlank()) {
            throw new IllegalStateException("webhook secret is empty");
        }

        url = url.trim();
        cachedWebhookUrl = url;
        return url;

    }

    static boolean isValidUpn(String upn) {
        return upn != null && UPN_PATTERN.matcher(upn.trim()).matches();
    }

    /*
     * 利用者が入力した文字から、メンションの記法（<at>）を取り除く。
     * 本文に <at> があると、意図しないメンションや投稿の失敗につながるため。
     */
    static String sanitize(String text) {
        if (text == null) {
            return "";
        }
        return text.replaceAll("(?i)</?at>", "");
    }

    /*
     * Webhook に送る JSON を作る。
     *
     * メンションの決まり:
     *   本文の「<at>名前</at>」と、msteams.entities の text を一字一句そろえる。
     *   mentioned.id には相手の UPN を入れる。
     */
    static String buildPayload(
            MessageRequest request,
            String destinationUpn) throws Exception {

        String destination = sanitize(request.getDestination());
        String receiver = sanitize(request.getReceiverName()).trim();

        /* 「自分の名前」は任意。空のときは、メール通知と同じく「（未入力）」と出す */
        if (receiver.isEmpty()) {
            receiver = "（未入力）";
        }
        String messageBody = sanitize(request.getMessageBody());

        boolean mention = isValidUpn(destinationUpn) && !destination.isEmpty();
        String mentionText = "<at>" + destination + "</at>";

        List<Object> body = new ArrayList<>();

        body.add(textBlock(
                "【電話伝言】" + destination + " 宛",
                Map.of("weight", "Bolder", "size", "Medium")));

        if (mention) {
            body.add(textBlock(mentionText + " さんへ伝言があります。", Map.of()));
        }

        Map<String, Object> facts = new LinkedHashMap<>();
        facts.put("type", "FactSet");
        facts.put("facts", List.of(
                Map.of("title", "伝言先", "value", destination),
                Map.of("title", "受電者", "value", receiver)));
        body.add(facts);

        body.add(textBlock(messageBody, Map.of("separator", true)));

        Map<String, Object> card = new LinkedHashMap<>();
        card.put("$schema", "http://adaptivecards.io/schemas/adaptive-card.json");
        card.put("type", "AdaptiveCard");
        card.put("version", "1.4");
        card.put("body", body);

        if (mention) {
            Map<String, Object> mentioned = new LinkedHashMap<>();
            mentioned.put("id", destinationUpn.trim());
            mentioned.put("name", destination);

            Map<String, Object> entity = new LinkedHashMap<>();
            entity.put("type", "mention");
            entity.put("text", mentionText);
            entity.put("mentioned", mentioned);

            Map<String, Object> msteams = new LinkedHashMap<>();
            msteams.put("entities", List.of(entity));
            card.put("msteams", msteams);
        }

        Map<String, Object> attachment = new LinkedHashMap<>();
        attachment.put("contentType", "application/vnd.microsoft.card.adaptive");
        attachment.put("contentUrl", null);
        attachment.put("content", card);

        Map<String, Object> payload = new LinkedHashMap<>();
        payload.put("type", "message");
        payload.put("attachments", List.of(attachment));

        return MAPPER.writeValueAsString(payload);

    }

    private static Map<String, Object> textBlock(
            String text,
            Map<String, Object> extra) {

        Map<String, Object> block = new LinkedHashMap<>();
        block.put("type", "TextBlock");
        block.put("text", text);
        block.put("wrap", true);
        block.putAll(extra);
        return block;

    }

}
