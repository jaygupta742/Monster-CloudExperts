public without sharing class UtmAttributionService {

    public static final Integer RETENTION_DAYS = 7;

    public class Snapshot {
        public String source;
        public String medium;
        public String campaign;
        public String content;
        public String term;
        public String leadSource;
        public Boolean retained = false;

        public Boolean hasUtm(){
            return String.isNotBlank(source) || String.isNotBlank(medium) || String.isNotBlank(campaign)
                || String.isNotBlank(content) || String.isNotBlank(term);
        }
    }

    // Converts an epoch-milliseconds string (e.g. '1794025800000') to Datetime; null if blank/invalid
    public static Datetime epochMsToDatetime(String epochMs){
        if (String.isBlank(epochMs) || !epochMs.trim().isNumeric())
            return null;
        return Datetime.newInstance(Long.valueOf(epochMs.trim()));
    }

    // preferredSlot must be an object {type, startTime, endTime}. Some senders send [] or "" when there is
    // no slot, which would make a typed JSON.deserialize fail for the whole request, so drop it in that case.
    // Also turns invisible Unicode spaces (EM SPACE, NBSP, zero-width, BOM ...), which copy-paste can leave
    // between JSON tokens, into plain spaces; the JSON parser rejects them.
    public static String sanitizePayload(String jsonBody){
        jsonBody = jsonBody.replaceAll('[\\u2000-\\u200B\\u00A0\\u202F\\u205F\\u3000\\uFEFF]', ' ');
        Object parsed = JSON.deserializeUntyped(jsonBody);
        dropInvalidSlot(parsed);
        return JSON.serialize(parsed);
    }

    private static void dropInvalidSlot(Object node){
        if (node instanceof List<Object>){
            for (Object child : (List<Object>) node) dropInvalidSlot(child);
        } else if (node instanceof Map<String, Object>){
            Map<String, Object> m = (Map<String, Object>) node;
            if (m.containsKey('preferredSlot') && !(m.get('preferredSlot') instanceof Map<String, Object>))
                m.remove('preferredSlot');
            for (Object child : m.values()) dropInvalidSlot(child);
        }
    }

    public static Boolean isCleverTap(String leadSource){
        return leadSource != null && leadSource.replace(' ', '').equalsIgnoreCase('clevertap');
    }

    // Records which integration the touch came from: adds it to Integration_Sources__c (never removes)
    // and stamps Integration_Tag__c with the latest touch. 'existing' needs Integration_Sources__c queried.
    public static Snapshot prepare(Account acc, Account existing, String integration){
        if (String.isNotBlank(integration)){
            Set<String> sources = new Set<String>();
            if (existing != null && String.isNotBlank(existing.Integration_Sources__c))
                sources.addAll(existing.Integration_Sources__c.split(';'));
            sources.add(integration);
            acc.Integration_Sources__c = String.join(new List<String>(sources), ';');
            acc.Integration_Tag__c = integration + '_' + Datetime.now().format('yyyy-MM-dd');
        }
        return prepare(acc, existing);
    }

    // Call before DML. 'acc' carries the incoming values, 'existing' is the queried
    // Account (needs Lead_Source1__c, Clevertap_Date__c and UTM fields) or null.
    public static Snapshot prepare(Account acc, Account existing){
        Snapshot snap = new Snapshot();
        snap.source = acc.UTM_Source__c;
        snap.medium = acc.UTM_Medium__c;
        snap.campaign = acc.UTM_Campaign__c;
        snap.content = acc.UTM_Content__c;
        snap.term = acc.UTM_Term__c;
        snap.leadSource = acc.Lead_Source1__c;

        if (isCleverTap(acc.Lead_Source1__c)){
            acc.Clevertap_Date__c = System.today();
        } else if (existing != null
                   && isCleverTap(existing.Lead_Source1__c)
                   && existing.Clevertap_Date__c != null
                   && existing.Clevertap_Date__c.addDays(RETENTION_DAYS) >= System.today()){
            acc.Lead_Source1__c = existing.Lead_Source1__c;
            acc.UTM_Source__c = existing.UTM_Source__c;
            acc.UTM_Medium__c = existing.UTM_Medium__c;
            acc.UTM_Campaign__c = existing.UTM_Campaign__c;
            acc.UTM_Content__c = existing.UTM_Content__c;
            acc.UTM_Term__c = existing.UTM_Term__c;
            snap.retained = true;
        }
        return snap;
    }

    // Call after a successful DML. Key = Account Id. Every touch is kept as a history row.
    public static void recordHistory(Map<Id, Snapshot> snapshotsByAccountId){
        if (snapshotsByAccountId.isEmpty()) return;

        List<UTM_History__c> rows = new List<UTM_History__c>();
        for (Id accId : snapshotsByAccountId.keySet()){
            Snapshot s = snapshotsByAccountId.get(accId);
            if (s == null || !s.hasUtm()) continue;
            rows.add(new UTM_History__c(
                Account__c = accId,
                UTM_Source__c = s.source,
                UTM_Medium__c = s.medium,
                UTM_Campaign__c = s.campaign,
                UTM_Content__c = s.content,
                UTM_Term__c = s.term,
                Lead_Source__c = s.leadSource,
                Attribution_Retained__c = s.retained,
                Captured_Date__c = System.now()
            ));
        }
        if (rows.isEmpty()) return;
        insert rows;
    }
}
