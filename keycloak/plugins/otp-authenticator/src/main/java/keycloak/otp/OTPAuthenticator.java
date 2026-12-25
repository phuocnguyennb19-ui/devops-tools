package keycloak.otp;

import com.nimbusds.jwt.JWTClaimsSet;
import jakarta.ws.rs.core.MultivaluedMap;
import jakarta.ws.rs.core.Response;
import org.keycloak.authentication.AuthenticationFlowContext;
import org.keycloak.authentication.AuthenticationFlowError;
import org.keycloak.authentication.Authenticator;
import org.keycloak.models.AuthenticatorConfigModel;
import org.keycloak.models.KeycloakSession;
import org.keycloak.models.RealmModel;
import org.keycloak.models.UserModel;

import java.util.Collections;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

public class OTPAuthenticator implements Authenticator {

    public OTPAuthenticator() {}

    // In-memory jti store to prevent replay attacks.
    // For production, replace with Redis or a persistent store.
    private static final Set<String> usedJtis = Collections.newSetFromMap(
        new ConcurrentHashMap<>()
    );

    @Override
    public void authenticate(AuthenticationFlowContext context) {
        MultivaluedMap<String, String> params = context
            .getHttpRequest()
            .getDecodedFormParameters();

        String otpAssertion = params.getFirst("otp_assertion");

        // If otp_assertion is present → OTP login flow
        // Otherwise                  → fallback to username/password flow
        if (otpAssertion != null && !otpAssertion.isEmpty()) {
            handleOTPLogin(context, params, otpAssertion);
        } else {
            handlePasswordLogin(context, params);
        }
    }

    // ─── OTP Login ────────────────────────────────────────────────────────────

    private void handleOTPLogin(AuthenticationFlowContext context,
                                 MultivaluedMap<String, String> params,
                                 String otpAssertion) {
        // Load public key from authenticator config
        AuthenticatorConfigModel config = context.getAuthenticatorConfig();
        if (config == null || !config.getConfig().containsKey("backend_public_key")) {
            context.failure(
                AuthenticationFlowError.INTERNAL_ERROR,
                errorResponse(500, "authenticator not configured")
            );
            return;
        }

        String publicKeyPem = config.getConfig().get("backend_public_key");

        try {
            JWTVerifier verifier = new JWTVerifier(publicKeyPem);
            JWTClaimsSet claims = verifier.verify(otpAssertion);

            // Prevent replay attack — each jti can only be used once
            String jti = claims.getJWTID();
            if (jti == null || usedJtis.contains(jti)) {
                context.failure(
                    AuthenticationFlowError.INVALID_CREDENTIALS,
                    errorResponse(401, "token already used")
                );
                return;
            }
            usedJtis.add(jti);

            // Look up user by username from JWT subject claim
            String username = claims.getSubject();
            UserModel user = context.getSession()
                .users()
                .getUserByUsername(context.getRealm(), username);

            if (user == null) {
                // Also try lookup by email in case subject is an email
                user = context.getSession()
                    .users()
                    .getUserByEmail(context.getRealm(), username);
            }

            if (user == null) {
                context.failure(AuthenticationFlowError.UNKNOWN_USER,
                    errorResponse(404, "user not found"));
                return;
            }

            if (!user.isEnabled()) {
                context.failure(AuthenticationFlowError.USER_DISABLED,
                    errorResponse(403, "user disabled"));
                return;
            }

            context.setUser(user);
            context.success();

        } catch (Exception e) {
            context.failure(
                AuthenticationFlowError.INVALID_CREDENTIALS,
                errorResponse(401, e.getMessage())
            );
        }
    }

    // ─── Username/Password Login ───────────────────────────────────────────────

    private void handlePasswordLogin(AuthenticationFlowContext context,
                                      MultivaluedMap<String, String> params) {
        String username = params.getFirst("username");
        String password = params.getFirst("password");

        if (username == null || password == null) {
            context.failure(
                AuthenticationFlowError.INVALID_CREDENTIALS,
                errorResponse(400, "missing username or password")
            );
            return;
        }

        // Look up user by username
        UserModel user = context.getSession()
            .users()
            .getUserByUsername(context.getRealm(), username);

        if (user == null) {
            // Fallback: try lookup by email
            user = context.getSession()
                .users()
                .getUserByEmail(context.getRealm(), username);
        }

        if (user == null) {
            context.failure(AuthenticationFlowError.UNKNOWN_USER,
                errorResponse(404, "user not found"));
            return;
        }

        if (!user.isEnabled()) {
            context.failure(AuthenticationFlowError.USER_DISABLED,
                errorResponse(403, "user disabled"));
            return;
        }

        // Verify password using Keycloak v26 API
        boolean valid = user.credentialManager()
            .isValid(
                org.keycloak.models.UserCredentialModel.password(password)
            );

        if (!valid) {
            context.failure(AuthenticationFlowError.INVALID_CREDENTIALS,
                errorResponse(401, "invalid password"));
            return;
        }

        context.setUser(user);
        context.success();
    }

    // ─── Helper ───────────────────────────────────────────────────────────────

    private Response errorResponse(int status, String message) {
        return Response.status(status)
            .entity("{\"error\":\"" + message + "\"}")
            .type("application/json")
            .build();
    }

    @Override
    public void action(AuthenticationFlowContext context) {}

    @Override
    public boolean requiresUser() { return false; }

    @Override
    public boolean configuredFor(KeycloakSession session, RealmModel realm, UserModel user) {
        return true;
    }

    @Override
    public void setRequiredActions(KeycloakSession session, RealmModel realm, UserModel user) {}

    @Override
    public void close() {}
}