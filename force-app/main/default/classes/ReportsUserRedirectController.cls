/**
 * Backs the "Open Reports & Dashboards" button (LWC reportsUserRedirectButton).
 *
 * Flow: custom-permission check -> config check -> rate-limit check ->
 *       JWT bearer token for the reports-only user -> frontdoor.jsp URL -> audit log row.
 *
 * Ordering matters: the token request is a callout, and Apex forbids a callout after
 * uncommitted DML, so the audit row is always written AFTER the callout. Failures are
 * returned (not thrown) because an exception from an @AuraEnabled method rolls back the
 * audit row we just wrote.
 *
 * The access token is never logged or stored; it only travels inside the returned URL.
 */
public with sharing class ReportsUserRedirectController {

    public static final String PERMISSION_NAME = 'Reports_User_Redirect';
    public static final String CONFIG_NAME = 'Default';

    public class RedirectResult {
        @AuraEnabled public Boolean success = false;
        @AuraEnabled public String url;
        @AuraEnabled public String message;
    }

    /** Seam so tests can avoid a real token exchange (Auth.JWTBearerTokenExchange can't be mocked). */
    public interface TokenProvider {
        String getAccessToken(String targetUsername, String consumerKey, String certName, String orgDomainUrl);
    }

    public class JwtTokenProvider implements TokenProvider {
        public String getAccessToken(String targetUsername, String consumerKey, String certName, String orgDomainUrl) {
            Auth.JWT jwt = new Auth.JWT();
            jwt.setSub(targetUsername);
            jwt.setAud(orgDomainUrl);
            jwt.setIss(consumerKey);
            Auth.JWS jws = new Auth.JWS(jwt, certName);
            Auth.JWTBearerTokenExchange exchange =
                new Auth.JWTBearerTokenExchange(orgDomainUrl + '/services/oauth2/token', jws);
            return exchange.getAccessToken();
        }
    }

    @TestVisible private static TokenProvider tokenProvider = new JwtTokenProvider();
    @TestVisible private static Reports_User_Redirect_Config__mdt configOverride;

    @AuraEnabled
    public static RedirectResult getRedirectUrl() {
        RedirectResult result = new RedirectResult();
        Reports_User_Redirect_Config__mdt cfg = loadConfig();
        String targetUsername = cfg == null ? null : cfg.Target_Username__c;

        if (!FeatureManagement.checkPermission(PERMISSION_NAME)) {
            return fail(result, 'Blocked', targetUsername, 'You do not have access to this feature.');
        }
        String configProblem = validateConfig(cfg);
        if (configProblem != null) {
            return fail(result, 'Failed', targetUsername, configProblem);
        }
        Integer maxPerMinute = cfg.Max_Requests_Per_Minute__c == null ? 0 : cfg.Max_Requests_Per_Minute__c.intValue();
        if (maxPerMinute > 0 && isRateLimited(UserInfo.getUserId(), maxPerMinute)) {
            return fail(result, 'Blocked', targetUsername, 'Too many attempts. Please wait a minute and try again.');
        }

        String orgDomainUrl = Url.getOrgDomainUrl().toExternalForm();
        String token;
        try {
            token = tokenProvider.getAccessToken(
                cfg.Target_Username__c, cfg.Consumer_Key__c, cfg.Certificate_Name__c, orgDomainUrl);
        } catch (Exception e) {
            // e.getMessage() from the OAuth endpoint describes the failure; it does not contain a token.
            return fail(result, 'Failed', targetUsername, 'Token request failed: ' + e.getMessage());
        }
        if (String.isBlank(token)) {
            return fail(result, 'Failed', targetUsername, 'Token request returned no access token.');
        }

        result.success = true;
        result.url = orgDomainUrl + '/secur/frontdoor.jsp?sid=' + EncodingUtil.urlEncode(token, 'UTF-8')
            + '&retURL=' + EncodingUtil.urlEncode(cfg.Landing_Path__c, 'UTF-8');
        writeLog('Success', targetUsername, null);
        return result;
    }

    // ---------------------------------------------------------------- helpers

    private static Reports_User_Redirect_Config__mdt loadConfig() {
        return configOverride != null
            ? configOverride
            : Reports_User_Redirect_Config__mdt.getInstance(CONFIG_NAME);
    }

    /** Returns a user-safe reason when the config can't be used, otherwise null. */
    @TestVisible
    private static String validateConfig(Reports_User_Redirect_Config__mdt cfg) {
        if (cfg == null || cfg.Is_Active__c != true) {
            return 'Reports access is currently disabled.';
        }
        if (String.isBlank(cfg.Target_Username__c) || String.isBlank(cfg.Consumer_Key__c)
                || String.isBlank(cfg.Certificate_Name__c) || String.isBlank(cfg.Landing_Path__c)) {
            return 'Reports access is not fully configured. Contact your administrator.';
        }
        // Guard against open redirects: only same-org relative paths ("/x", never "//host" or "http:").
        if (!cfg.Landing_Path__c.startsWith('/') || cfg.Landing_Path__c.startsWith('//')) {
            return 'Reports landing path is invalid. Contact your administrator.';
        }
        return null;
    }

    /**
     * Has this user already started `maxPerMinute` redirects in the last minute?
     * Called only when the limit is > 0. Reports_Redirect_Log__c is Private-sharing and each
     * row is owned by the user who clicked, so this class (with sharing) sees only their rows.
     */
    @TestVisible
    private static Boolean isRateLimited(Id userId, Integer maxPerMinute) {
        // Only Success and Failed rows count: both involve a token request. Blocked rows (no permission,
        // rate limited) are excluded so that clicking while locked out can't extend the lockout.
        Datetime windowStart = Datetime.now().addMinutes(-1);
        Integer recentAttempts = [
            SELECT COUNT()
            FROM Reports_Redirect_Log__c
            WHERE Initiated_By__c = :userId
              AND CreatedDate >= :windowStart
              AND Status__c IN ('Success', 'Failed')
        ];
        return recentAttempts >= maxPerMinute;
    }

    private static RedirectResult fail(RedirectResult result, String status, String targetUsername, String message) {
        result.success = false;
        result.message = message;
        writeLog(status, targetUsername, message);
        return result;
    }

    private static void writeLog(String status, String targetUsername, String message) {
        insert new Reports_Redirect_Log__c(
            Initiated_By__c = UserInfo.getUserId(),
            Target_Username__c = targetUsername,
            Source_Ip__c = currentSourceIp(),
            Status__c = status,
            Error_Message__c = message == null ? null : message.left(2000)
        );
    }

    private static String currentSourceIp() {
        // getCurrentSession() throws System.UnexpectedException (uncatchable) when there is no UI
        // session, which is always the case in Apex tests. A real button click always has one.
        if (Test.isRunningTest()) {
            return null;
        }
        try {
            Map<String, String> session = Auth.SessionManagement.getCurrentSession();
            return session == null ? null : session.get('SourceIp');
        } catch (Exception e) {
            return null;
        }
    }
}
