public without sharing class SlackSignature {

    /** Slack signing check: v0=HMAC_SHA256(secret, "v0:{timestamp}:{raw body}"), max 5 minutes old. */
    public static Boolean isValid(String secret, String timestamp, String body, String signature) {
        if (String.isBlank(secret) || String.isBlank(timestamp) || String.isBlank(signature) || body == null) {
            return false;
        }
        Long ts;
        try {
            ts = Long.valueOf(timestamp);
        } catch (Exception e) {
            return false;
        }
        Long nowSec = System.currentTimeMillis() / 1000;
        if (Math.abs(nowSec - ts) > 300) return false;
        return safeEquals(compute(secret, timestamp, body), signature);
    }

    public static String compute(String secret, String timestamp, String body) {
        Blob mac = Crypto.generateMac('hmacSHA256',
            Blob.valueOf('v0:' + timestamp + ':' + body), Blob.valueOf(secret));
        return 'v0=' + EncodingUtil.convertToHex(mac);
    }

    private static Boolean safeEquals(String a, String b) {
        if (a.length() != b.length()) return false;
        Integer diff = 0;
        for (Integer i = 0; i < a.length(); i++) {
            diff = diff | (a.charAt(i) ^ b.charAt(i));
        }
        return diff == 0;
    }
}