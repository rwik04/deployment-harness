#!/bin/sh
# Fix SASL permissions for postfix user
# This script ensures postfix user can access /etc/sasldb2

# Add postfix user to sasl group
usermod -a -G sasl postfix 2>/dev/null || true

# Ensure sasldb2 is readable by postfix user
if [ -f /etc/sasldb2 ]; then
    chmod 640 /etc/sasldb2
    chgrp sasl /etc/sasldb2
fi

# Create SASL user if SMTP_USER is set and user doesn't exist
if [ -n "$SMTP_USER" ] && [ -f /etc/sasldb2 ]; then
    # Parse SMTP_USER (format: username:password or user1:pass1,user2:pass2)
    echo "$SMTP_USER" | tr ',' '\n' | while IFS=':' read -r username password; do
        if [ -n "$username" ] && [ -n "$password" ]; then
            # Check if user already exists
            if ! sasldblistusers2 2>/dev/null | grep -q "^${username}@"; then
                # Create user with domain from HOSTNAME or default
                domain="${HOSTNAME:-mail.finaiance.com}"
                echo "$password" | saslpasswd2 -p -c -u "$domain" "$username" 2>/dev/null || true
            fi
        fi
    done
    # Fix permissions again after creating user
    if [ -f /etc/sasldb2 ]; then
        chmod 640 /etc/sasldb2
        chgrp sasl /etc/sasldb2
    fi
fi

# Execute the original command in background and wait for postfix to start
"$@" &
CMD_PID=$!

# Wait for postfix to be ready
sleep 10

# Fix postfix configuration to allow authenticated users on submission port
# Update master.cf to enable submission service options
if [ -f /etc/postfix/master.cf ]; then
    # Wait a bit more for postfix to fully initialize
    sleep 5
    
    # Modify master.cf to enable submission service with proper client restrictions
    # The submission port should allow all clients (they'll authenticate), then use relay restrictions
    sed -i '/^submission /{n; /^#/!b; :a; n; /^#/s/^#//; /smtpd_client_restrictions/s/\$mua_client_restrictions/permit/; /smtpd_relay_restrictions/!ba; }' /etc/postfix/master.cf 2>/dev/null || true
    
    # Alternative: Use postconf to set service-specific options
    # For submission service, allow all clients (auth will happen later)
    postconf -P "submission/unix/smtpd_client_restrictions=permit" 2>/dev/null || true
    
    # Reload postfix to apply changes
    postfix reload 2>/dev/null || true
fi

# Wait for the command to finish
wait $CMD_PID

