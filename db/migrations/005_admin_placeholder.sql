INSERT INTO usuarios (username, password_hash, rol)
VALUES ('admin', 'admin', 'admin')
ON CONFLICT (username) DO NOTHING;
